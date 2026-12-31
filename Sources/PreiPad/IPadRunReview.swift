#if os(iOS)
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI

/// The files one reply changed on its host, below the message it ended with.
struct IPadRunReviewCard: View {
    @EnvironmentObject private var model: IPadModel
    let review: RunReview
    let session: ChatSession
    @State private var revert: HostRevertRequest?

    var body: some View {
        let hostName = session.place?.host.displayName ?? "the host"
        let count = review.changes.count + (review.skipped ?? 0)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Label(review.changesUnavailable ? "Changes unavailable" : "Changed \(count) \(count == 1 ? "file" : "files")",
                      systemImage: review.changesUnavailable ? "exclamationmark.triangle"
                        : review.isReviewed ? "checkmark.circle" : "plus.forwardslash.minus")
                    .font(.callout.weight(.medium))
                Group {
                    Text("on \(session.place?.title ?? hostName)")
                    if review.isReviewed { Text("Reviewed") }
                }
                .font(.caption).foregroundStyle(.paneSecondary)
                Spacer(minLength: 0)
                if !review.changesUnavailable, !review.changes.isEmpty, model.chatHost(session) != nil { reviewButton }
            }
            .lineLimit(1)
            ForEach(review.changes) { change in
                let diff = SmartEntry.runDiff(chatID: session.id, reviewID: review.id, path: change.path)
                Button { model.openLink(diff, from: session.id) } label: { row(change) }
                    .buttonStyle(.plain)
                    .contextMenu {
                        ChangeOpenMenu { model.openLink(diff, placement: $0, from: session.id) }
                        Divider()
                        Button("Revert File…") { revert = HostRevertRequest(review, paths: [change.path]) }
                            .disabled(review.revertedPaths.contains(change.path) || session.isRunning)
                    }
            }
            if review.changesUnavailable {
                Text(RunReview.unavailable(on: hostName, branch: session.place?.branch))
                    .font(.caption).foregroundStyle(.paneSecondary)
            } else if let skipped = review.skipped {
                Text("\(skipped) changed \(skipped == 1 ? "file isn’t" : "files aren’t") shown: binary, large or private.")
                    .font(.caption).foregroundStyle(.paneSecondary)
            }
            HStack(spacing: 8) {
                if model.git != nil, let place = session.place, model.chatHost(session) != nil {
                    chatChangesButton(for: place) { model.showWorkingChanges(of: place, from: session.id) }
                }
                let open = review.changes.map(\.path).filter { !review.revertedPaths.contains($0) }
                if !open.isEmpty {
                    Button("Revert Run…") { revert = HostRevertRequest(review, paths: Set(open)) }
                        .disabled(session.isRunning)
                }
                if !review.isReviewed {
                    Button("Mark as Reviewed") { model.markReviewed(review.id, in: session.id) }
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            if let agentReview = review.agentReview {
                Divider()
                RunAgentReviewSection(agentReview, approval: model.reviewApprovals[review.id], isChatFinished: session.isFinished,
                                      interruption: model.reviewProblem(review.id).map { problem in
                                          (problem, { model.remoteReviews[review.id]?.run.retry() })
                                      }) {
                    model.stopAutoReview(review.id, in: session.id)
                } sendToChat: {
                    model.sendAutoReviewToChat(review.id, in: session.id)
                } answer: { request, decision in
                    model.answerReviewApproval(review.id, request, decision)
                } reply: {
                    IPadChatReply(text: $0)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .chatCardSurface()
        .sheet(item: $revert) { HostRevertSheet(request: $0, chatID: session.id, model: model) }
    }

    private var reviewButton: some View {
        RunReviewButton(
            isChatFinished: session.isFinished,
            avoiding: AgentModelStore.ReviewModelChoice(provider: session.provider, model: model.chatModel(session).option.value),
            scope: model.chatModelScope(session)
        ) { choice, sendsBack in
            if sendsBack {
                model.startAutoReview(review, in: session.id, provider: choice.provider, model: choice.model,
                                      autoApproveCommands: AgentModelStore.shared.reviewInAutoApproveCommands)
            } else {
                model.reviewRunChanges(review, in: session.id, provider: choice.provider, model: choice.model.value)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .task {
            // The host's own models, asked for once per chat instead of by every card in it.
            if session.reviews.last?.id == review.id { model.refreshHostModels(for: session, allProviders: true) }
        }
    }

    private func row(_ change: RunFileChange) -> some View {
        HStack(spacing: 6) {
            GitStatusLabel(code: "." + change.kind.code, compact: true)
            Text(change.path).lineLimit(1).truncationMode(.middle)
            if !change.isReported {
                Text("observed during this run").font(.caption).foregroundStyle(.paneSecondary)
            }
            if review.revertedPaths.contains(change.path) {
                Text("Reverted").font(.caption).foregroundStyle(.paneSecondary)
            }
            Spacer(minLength: 8)
            if change.hasDiff {
                Text("+\(change.added)").foregroundStyle(.green)
                Text("−\(change.removed)").foregroundStyle(.red)
            }
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .font(.callout)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

/// One changed file's diff, with arrows to the reply's other files.
struct IPadRunDiff: View {
    @EnvironmentObject private var model: IPadModel
    let ref: SmartEntry.RunDiffRef
    let entryID: SmartEntry.ID
    @State private var revert: HostRevertRequest?

    var body: some View {
        if let review = model.chats.session(ref.chatID)?.reviews.first(where: { $0.id == ref.reviewID }),
           let index = review.changes.firstIndex(where: { $0.path == ref.path }) {
            let changes = review.changes, path = changes[index].path
            VStack(spacing: 0) {
                HStack {
                    if changes.count > 1 {
                        Group {
                            Button("Previous Changed File", systemImage: "chevron.left") { show(changes[index - 1]) }
                                .disabled(index == 0)
                            Text("\(index + 1) / \(changes.count)").monospacedDigit()
                            Button("Next Changed File", systemImage: "chevron.right") { show(changes[index + 1]) }
                                .disabled(index == changes.count - 1)
                        }
                        .labelStyle(.iconOnly)
                    }
                    Spacer()
                    if review.revertedPaths.contains(path) {
                        Text("Reverted").font(.caption).foregroundStyle(.paneSecondary)
                    } else {
                        Button("Revert File…") { revert = HostRevertRequest(review, paths: [path]) }
                            .controlSize(.small)
                            .disabled(model.chats.session(ref.chatID)?.isRunning == true)
                    }
                }
                .padding(8)
                Divider()
                ChangeDiffDocument(change: changes[index]) {
                    DiffDocumentView(document: $0, prefersSplit: model.settings.string(for: .editorDiffLayout) != "unified")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .sheet(item: $revert) { HostRevertSheet(request: $0, chatID: ref.chatID, model: model) }
        } else {
            ContentUnavailableView("Change Unavailable", systemImage: "plusminus")
        }
    }

    private func show(_ change: RunFileChange) {
        model.showInPlace(.runDiff(chatID: ref.chatID, reviewID: ref.reviewID, path: change.path), replacing: entryID)
    }
}
#endif
