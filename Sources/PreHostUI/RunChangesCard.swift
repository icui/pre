import EditorCore
import PreWorkspaceUI
import SwiftUI

/// Reverting files on this device, for a chat that ran here. A chat on a host uses `HostRevertSheet`.
public struct LocalRunRevert {
    let plan: (Set<String>) -> [RunRevertPlan]
    let apply: ([RunRevertPlan], [String: [MergeSide]]) -> Void

    public init(plan: @escaping (Set<String>) -> [RunRevertPlan], apply: @escaping ([RunRevertPlan], [String: [MergeSide]]) -> Void) {
        self.plan = plan
        self.apply = apply
    }
}

private final class RunRevertState: ObservableObject {
    @Published var here: RunRevertRequest?
    @Published var onHost: HostRevertRequest?

    func start(_ paths: Set<String>, of review: RunReview, here local: LocalRunRevert?) {
        if let local {
            here = RunRevertRequest(plans: local.plan(paths), changes: review.changes)
        } else {
            onHost = HostRevertRequest(review, paths: paths)
        }
    }
}

private struct RunRevertSheets<Model: RemoteChatCoordinator>: ViewModifier {
    @ObservedObject var state: RunRevertState
    let chatID: String
    let model: Model
    let local: LocalRunRevert?

    func body(content: Content) -> some View {
        content
            .sheet(item: $state.here) { request in
                RunRevertSheet(request: request) { local?.apply(request.plans, $0) }
            }
            .sheet(item: $state.onHost) { HostRevertSheet(request: $0, chatID: chatID, model: model) }
    }
}

/// What a changed file's row and diff header say about it.
private struct RunChangeSummary: View {
    let change: RunFileChange
    let isReverted: Bool
    var isTitle = false

    var body: some View {
        GitStatusLabel(code: "." + change.kind.code, compact: true)
        Text(change.path).fontWeight(isTitle ? .medium : nil).lineLimit(1).truncationMode(.middle)
        if !change.isReported {
            Text("observed during this run")
                .font(.caption).foregroundStyle(.paneSecondary)
                .lineLimit(1)
                .help("The agent didn’t report this edit. A command it ran, a build or you may have made it.")
        }
        if !isTitle { Spacer(minLength: 8) }
        Group {
            if isReverted { Text("Reverted").font(.caption).foregroundStyle(.paneSecondary) }
            if change.hasDiff {
                Text("+\(change.added)").foregroundStyle(.green)
                Text("−\(change.removed)").foregroundStyle(.red)
            }
        }
        .fixedSize()
    }
}

/// One run's changed files below the message it ended after, on Mac and iPad: each opens its diff.
/// Reviewing is separate from whether a run is going.
public struct RunChangesCard<Model: RemoteChatCoordinator & ObservableObject, ReviewButton: View, Reply: View>: View {
    /// What each app does itself.
    public struct Actions {
        let openDiff: (SmartEntry, LinkPlacement) -> Void
        let openFile: (RunFileChange, LinkPlacement) -> Void
        /// Nil without a Git repository.
        let showInChanges: ((ChatPlace) -> Void)?
        let stopReview: () -> Void
        let answerReview: (AgentApprovalRequest, AgentApprovalDecision) -> Void

        public init(openDiff: @escaping (SmartEntry, LinkPlacement) -> Void, openFile: @escaping (RunFileChange, LinkPlacement) -> Void,
                    showInChanges: ((ChatPlace) -> Void)?, stopReview: @escaping () -> Void,
                    answerReview: @escaping (AgentApprovalRequest, AgentApprovalDecision) -> Void) {
            self.openDiff = openDiff
            self.openFile = openFile
            self.showInChanges = showInChanges
            self.stopReview = stopReview
            self.answerReview = answerReview
        }
    }

    let review: RunReview
    let session: ChatSession
    @ObservedObject var model: Model
    let actions: Actions
    let localRevert: LocalRunRevert?
    /// Commit…, for a chat on this Mac.
    let commit: AnyView?
    let reviewButton: ReviewButton
    let reply: (String) -> Reply
    @StateObject private var revert = RunRevertState()

    public init(review: RunReview, session: ChatSession, model: Model, actions: Actions, localRevert: LocalRunRevert? = nil,
                commit: AnyView? = nil, @ViewBuilder reviewButton: () -> ReviewButton, @ViewBuilder reply: @escaping (String) -> Reply) {
        self.review = review
        self.session = session
        self.model = model
        self.actions = actions
        self.localRevert = localRevert
        self.commit = commit
        self.reviewButton = reviewButton()
        self.reply = reply
    }

    /// Where the run changed files, or nil for the files here.
    private var hostPlace: ChatPlace? { session.place.flatMap { $0.host.hostID == nil ? nil : $0 } }
    /// A reply is running there, so its files can't be reverted yet.
    private var isHostBusy: Bool { hostPlace != nil && session.isRunning }
    private var isReachable: Bool { model.canReachFiles(of: session) }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            ForEach(review.changes) { row($0) }
            omittedRows
            note
            footer
            if let agentReview = review.agentReview {
                Divider()
                RunAgentReviewSection(agentReview, approval: model.reviewApprovals[review.id], isChatFinished: session.isFinished,
                                      interruption: model.reviewProblem(review.id).map { problem in
                                          (problem, { model.remoteReviews[review.id]?.run.retry() })
                                      },
                                      stop: actions.stopReview,
                                      sendToChat: { model.sendAutoReviewToChat(review.id, in: session.id) },
                                      answer: actions.answerReview, reply: reply)
                    .cardButtons()
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .paneCardSurface(cornerRadius: 8)
        .modifier(RunRevertSheets(state: revert, chatID: session.id, model: model, local: localRevert))
    }

    private var header: some View {
        HStack(spacing: 8) {
            let count = review.changedCount
            Label(review.changesUnavailable ? "Changes unavailable" : "Changed \(count) \(count == 1 ? "file" : "files")",
                  systemImage: review.changesUnavailable ? "exclamationmark.triangle" : review.isReviewed ? "checkmark.circle" : "plus.forwardslash.minus")
                .font(.callout.weight(.medium))
            Group {
                if let hostPlace { Text("on \(hostPlace.title)") }
                if review.isReviewed { Text("Reviewed") }
            }
            .font(.caption)
            .foregroundStyle(.paneSecondary)
            Spacer(minLength: 8)
            if !review.changesUnavailable, review.changedCount > 0, isReachable { reviewButton.cardButtons() }
        }
        .lineLimit(1)
    }

    private func row(_ change: RunFileChange) -> some View {
        let diff = SmartEntry.runDiff(chatID: session.id, reviewID: review.id, path: change.path)
        let isReverted = review.revertedPaths.contains(change.path)
        return Button { actions.openDiff(diff, .forClick) } label: {
            HStack(spacing: 6) {
                RunChangeSummary(change: change, isReverted: isReverted)
                #if os(iOS)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                #endif
            }
            .font(.callout)
            #if os(iOS)
            .padding(.vertical, 6)
            #else
            .padding(.vertical, 2)
            #endif
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            ChangeOpenMenu { actions.openDiff(diff, $0) }
            if change.kind != .deleted, isReachable {
                Divider()
                Button("Open File") { actions.openFile(change, .automatic) }
            }
            Divider()
            Button("Revert File…") { revert.start([change.path], of: review, here: localRevert) }
                .disabled(isReverted || isHostBusy)
        }
        .accessibilityLabel("\(change.path), \(change.kind.rawValue)\(change.isReported ? "" : ", observed during this run")\(isReverted ? ", reverted" : "")")
    }

    /// Files the host named without sending them, so there's no diff to open.
    @ViewBuilder
    private var omittedRows: some View {
        let files = review.omitted ?? []
        ForEach(files.prefix(20), id: \.path) { file in
            HStack(spacing: 6) {
                Image(systemName: "eye.slash").font(.caption).accessibilityHidden(true)
                Text(file.path).font(.callout).lineLimit(1).truncationMode(.middle).help(file.path)
                Spacer(minLength: 8)
                Text(file.reason.label).font(.caption).lineLimit(1)
            }
            .foregroundStyle(.paneSecondary)
            #if os(iOS)
            .padding(.vertical, 6)
            #else
            .padding(.vertical, 2)
            #endif
            .accessibilityElement(children: .combine)
        }
        if files.count > 20 {
            Text("…and \(files.count - 20) more without a diff").font(.caption).foregroundStyle(.paneSecondary)
        }
    }

    @ViewBuilder
    private var note: some View {
        let text: String? = if review.changesUnavailable {
            hostPlace.map { RunReview.unavailable(on: $0.host.displayName, branch: $0.branch) }
                ?? "Pre couldn’t compare the workspace after this turn. Check your files for edits."
        } else if review.isTruncated {
            "The folder has more than 20,000 files; changes past those weren’t checked."
        } else { nil }
        if let text { Text(text).font(.caption).foregroundStyle(.paneSecondary) }
    }

    @ViewBuilder
    private var footer: some View {
        let open = Set(review.changes.map(\.path)).subtracting(review.revertedPaths)
        let previous = session.review(before: review.id).flatMap { RunReview.canStack($0, under: review) ? $0 : nil }
        let changes = isReachable ? hostPlace.flatMap { place in actions.showInChanges.map { show in (place, show) } } : nil
        if !open.isEmpty || !review.isReviewed || previous != nil || changes != nil || commit != nil {
            let first = Group {
                if let previous {
                    Button("Stack Previous", systemImage: "square.stack") { model.stackPreviousRun(review.id, in: session.id) }
                        .disabled(review.agentReview?.status == .running || previous.agentReview?.status == .running)
                        .help("Merge the previous run’s changes into this card, so both runs are reviewed, reverted and committed together")
                }
                if let (place, show) = changes {
                    chatChangesButton(for: place) { show(place) }
                }
            }
            .fixedSize()
            let second = Group {
                if !open.isEmpty {
                    Button("Revert…", systemImage: "arrow.uturn.backward") { revert.start(open, of: review, here: localRevert) }
                        .accessibilityLabel("Revert Run…")
                        .disabled(isHostBusy)
                        .help("Restore the files this run changed\(hostPlace.map { " on \($0.host.displayName)" } ?? "") to their versions from before it")
                }
                if !review.isReviewed {
                    Button("Reviewed", systemImage: "checkmark.circle") { model.markRunReviewed(review.id, in: session.id) }
                        .accessibilityLabel("Mark as Reviewed")
                        .help("Mark this run’s changes as reviewed without modifying any files")
                }
            }
            .fixedSize()
            // Two rows in a narrow pane.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { first; second; Spacer(minLength: 0); commit }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) { first }
                    HStack(spacing: 8) { second; Spacer(minLength: 0); commit }
                }
            }
            .cardButtons()
            .padding(.top, 2)
        }
    }
}

private extension View {
    /// iPad buttons need a visible shape; the Mac's have one.
    func cardButtons() -> some View {
        #if os(iOS)
        buttonStyle(.bordered).controlSize(.small)
        #else
        controlSize(.small)
        #endif
    }
}

/// Above one changed file's diff on Mac and iPad: the file, arrows to the run's others, and what can be done with it.
public struct RunDiffHeader<Model: RemoteChatCoordinator>: View {
    let review: RunReview
    let index: Int
    let session: ChatSession
    let model: Model
    let localRevert: LocalRunRevert?
    let show: (Int) -> Void
    let openFile: (RunFileChange, LinkPlacement) -> Void
    @StateObject private var revert = RunRevertState()

    public init(review: RunReview, index: Int, session: ChatSession, model: Model, localRevert: LocalRunRevert? = nil,
                show: @escaping (Int) -> Void, openFile: @escaping (RunFileChange, LinkPlacement) -> Void) {
        self.review = review
        self.index = index
        self.session = session
        self.model = model
        self.localRevert = localRevert
        self.show = show
        self.openFile = openFile
    }

    public var body: some View {
        let change = review.changes[index]
        let isReverted = review.revertedPaths.contains(change.path)
        HStack(spacing: 8) {
            RunChangeSummary(change: change, isReverted: isReverted, isTitle: true).font(.callout)
            Spacer(minLength: 8)
            if review.changes.count > 1 {
                HStack(spacing: 2) {
                    Text("\(index + 1) / \(review.changes.count)")
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                        .monospacedDigit()
                        .padding(.trailing, 4)
                    arrow("Previous", "chevron.left", to: index - 1)
                    arrow("Next", "chevron.right", to: index + 1)
                }
                .fixedSize()
            }
            Group {
                if !isReverted {
                    Button("Revert File…") { revert.start([change.path], of: review, here: localRevert) }
                        .disabled(session.place?.host.hostID != nil && session.isRunning)
                        .help("Restore \(change.path) to its version from before this run")
                }
                if change.kind != .deleted, model.canReachFiles(of: session) {
                    Button("Open File") { openFile(change, .forClick) }
                        .help("Open \(change.path) in the editor")
                }
            }
            .fixedSize()
            .cardButtons()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .modifier(RunRevertSheets(state: revert, chatID: session.id, model: model, local: localRevert))
    }

    private func arrow(_ name: String, _ image: String, to target: Int) -> some View {
        let isValid = review.changes.indices.contains(target)
        return Button { show(target) } label: { Image(systemName: image) }
            .buttonStyle(FlatToolbarButtonStyle())
            .disabled(!isValid)
            .help(isValid ? "\(name): \(review.changes[target].path)" : "\(name) Changed File")
            .accessibilityLabel("\(name) Changed File")
    }
}

public extension RemoteChatCoordinator {
    /// False once the chat's host is gone from Settings: its files can't be read there, and the ones here may differ.
    func canReachFiles(of session: ChatSession) -> Bool {
        session.place?.host.hostID == nil || hostChatTarget(session) != nil
    }

    func markRunReviewed(_ reviewID: UUID, in id: String) {
        chats.update(id) { $0.markReviewed(reviewID) }
        checkpointChats()
    }

    /// Merges the run card before `reviewID`'s into it, so both runs' changes are reviewed,
    /// reverted and marked reviewed together. Not while either card's inline review runs.
    func stackPreviousRun(_ reviewID: UUID, in id: String) {
        guard let session = chats.session(id),
              let later = session.reviews.first(where: { $0.id == reviewID }),
              let earlier = session.review(before: reviewID), RunReview.canStack(earlier, under: later),
              later.agentReview?.status != .running, earlier.agentReview?.status != .running else { return }
        let conflicts = RunReview.stackConflicts(earlier, under: later)
        guard conflicts.isEmpty else {
            let names = conflicts.count == 1 ? conflicts[0] : "\(conflicts.count) files (\(conflicts.joined(separator: ", ")))"
            chats.update(id) {
                $0.messages.append(ChatMessage(role: .notice, text: "Couldn’t stack the runs: \(names) changed between them, was reverted on one card or has a diff on only one, so a stacked revert could undo the wrong edits. Review these runs separately."))
            }
            checkpointChats()
            return
        }
        let workspace = chatWorkspace
        Task { [weak self] in
            let stacked = await Task.detached(priority: .userInitiated) {
                RunReview.stacking(earlier, under: later)
            }.value
            guard let self, chatWorkspace == workspace else { return }
            chats.update(id) { $0.applyStack(stacked, earlier: earlier, later: later) }
            checkpointChats()
        }
    }
}
