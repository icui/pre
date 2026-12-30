import EditorCore
import PreCore
import PreHostClient
import PreWorkspaceUI
import SwiftUI

extension HostWorktreeSource {
    /// What reverting `changes` would do to the files in `worktree`, or in the synced folder without one.
    func revertPlans(for changes: [RunFileChange], in worktree: String?) async throws -> [RunRevertPlan] {
        try await connected { connection in
            let id = try await revertFolder(worktree, over: connection)
            var plans: [RunRevertPlan] = []
            for change in changes {
                guard change.hasDiff else {
                    plans.append(RunRevertPlan(change: change, current: nil))
                    continue
                }
                switch try await connection.readForRevert(change.path, in: id) {
                case .missing: plans.append(RunRevertPlan(change: change, current: nil))
                case .unavailable(let reason): plans.append(RunRevertPlan(path: change.path, unavailable: reason))
                case .contents(let data):
                    let text = data.contains(0) ? nil : String(data: data, encoding: .utf8)
                    // The host checks attributes. This catches a CRLF file that Git converts without naming an ending.
                    let isConverted = text?.utf8.contains(13) == true
                        && ![change.before, change.after].contains { $0?.text?.utf8.contains(13) == true }
                    plans.append(isConverted ? RunRevertPlan(path: change.path, unavailable: "Git converts its line endings on the host.")
                        : RunRevertPlan(change: change, current: text, currentIsText: text != nil))
                }
            }
            return plans
        }
    }

    /// Writes the planned reverts on the host, and says which files are now reverted and what went wrong with others.
    func revert(_ plans: [RunRevertPlan], choices: [String: [MergeSide]], in worktree: String?) async throws -> (reverted: [String], failures: [String]) {
        try await connected { connection in
            let id = try await revertFolder(worktree, over: connection)
            var reverted: [String] = [], failures: [String] = []
            for plan in plans {
                if plan.status == .alreadyReverted { reverted.append(plan.path) }
                // Keeping the current version everywhere writes nothing; the file stays revertible.
                guard let action = plan.action(choosing: choices[plan.path] ?? []) else { continue }
                var contents: Data?
                if case .write(let text) = action { contents = Data(text.utf8) }
                guard contents?.count ?? 0 <= ServerProtocol.maxFileRead else {
                    failures.append("\(plan.path): It would be larger than 1 MB.")
                    continue
                }
                do {
                    try await connection.revertFile(plan.path, in: id, from: plan.current.map { Data($0.utf8) }, to: contents)
                    reverted.append(plan.path)
                } catch HostConnectionError.failure(.folderHeld) {
                    failures.append("\(plan.path): An agent is editing files there. Try again when it’s done.")
                    break
                } catch HostConnectionError.failure(let failure) {
                    failures.append("\(plan.path): \(HostConnectionError.failure(failure).localizedDescription)")
                } catch {
                    // The connection is gone, so the rest can't be reached either.
                    failures.append("\(plan.path): \(error.localizedDescription)")
                    break
                }
            }
            return (reverted, failures)
        }
    }

    private func revertFolder(_ worktree: String?, over connection: HostConnection) async throws -> String {
        if let worktree { return worktree }
        guard let folder = try await connection.worktrees().first(where: \.isSyncedFolder) else {
            throw GitSnapshot.Failure.refused("There’s no synced copy on \(place).")
        }
        return folder.id
    }
}

public extension RemoteChatCoordinator {
    private func revertSource(_ session: ChatSession) throws -> (source: HostWorktreeSource, host: ExecutionHostProfile) {
        guard let root = chatRoot, let hosts = chatHosts, let project = HostProjectIDs.known(for: root),
              let host = hosts.list.hosts.first(where: { $0.id == session.place?.host.hostID }) else {
            throw GitSnapshot.Failure.refused("The host this chat ran on is no longer set up on this device.")
        }
        return (HostWorktreeSource(host: host, backend: hosts.backend) { project }, host)
    }

    fileprivate func planHostRevert(_ changes: [RunFileChange], in id: String) async throws -> [RunRevertPlan] {
        guard let session = chats.session(id) else { return [] }
        return try await revertSource(session).source.revertPlans(for: changes, in: session.place?.worktree?.id)
    }

    /// Reverts on the host, marks the files on the card and notes the result in the chat.
    fileprivate func applyHostRevert(_ plans: [RunRevertPlan], choices: [String: [MergeSide]], reviewID: UUID, in id: String) {
        guard let session = chats.session(id) else { return }
        let workspace = chatWorkspace, name = session.place?.title ?? "the host"
        Task {
            var notices: [String] = [], reverted: [String] = []
            do {
                let (source, host) = try revertSource(session)
                let result = try await source.revert(plans, choices: choices, in: session.place?.worktree?.id)
                reverted = result.reverted
                if !reverted.isEmpty {
                    notices.append("Reverted \(reverted.count == 1 ? reverted[0] : "\(reverted.count) files") on \(name) to before the run.")
                }
                notices += result.failures.map { "Couldn’t revert \($0)" }
                if chatWorkspace == workspace { hostFilesChanged(in: session, on: host) }
            } catch { notices.append("Couldn’t revert on \(name): \(error.localizedDescription)") }
            guard chatWorkspace == workspace else { return }
            chats.update(id) { chat in
                chat.markReverted(reverted, in: reviewID)
                chat.messages += notices.map { ChatMessage(role: .notice, text: $0) }
            }
            checkpointChats()
        }
    }
}

/// Files to revert on the host a chat ran on.
public struct HostRevertRequest: Identifiable {
    public let id = UUID()
    let reviewID: UUID
    let changes: [RunFileChange]

    public init(_ review: RunReview, paths: Set<String>) {
        reviewID = review.id
        changes = review.changes.filter { paths.contains($0.path) }
    }
}

/// Reads the files on the host, then asks as for a chat on this device.
public struct HostRevertSheet<Model: RemoteChatCoordinator>: View {
    let request: HostRevertRequest
    let chatID: String
    let model: Model
    @Environment(\.dismiss) private var dismiss
    @StateObject private var state = LoadState()

    private final class LoadState: ObservableObject {
        @Published var plans: RunRevertRequest?
        @Published var problem: String?
    }

    public init(request: HostRevertRequest, chatID: String, model: Model) {
        self.request = request
        self.chatID = chatID
        self.model = model
    }

    private var hostName: String { model.chats.session(chatID)?.place?.title ?? "the host" }

    public var body: some View {
        if let plans = state.plans {
            RunRevertSheet(request: plans, hostName: hostName) {
                model.applyHostRevert(plans.plans, choices: $0, reviewID: request.reviewID, in: chatID)
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                if let problem = state.problem {
                    Text("Can’t Revert").font(.headline)
                    Text(problem).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Checking files on \(hostName)…")
                    }
                }
                HStack {
                    Spacer()
                    Button(state.problem == nil ? "Cancel" : "Close", role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
            .padding(20)
            #if os(macOS)
            .frame(width: 420)
            #endif
            .task {
                do {
                    state.plans = RunRevertRequest(plans: try await model.planHostRevert(request.changes, in: chatID), changes: request.changes)
                } catch { if !Task.isCancelled { state.problem = error.localizedDescription } }
            }
        }
    }
}
