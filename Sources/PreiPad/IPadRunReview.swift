#if os(iOS)
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI

/// The iPad's part of a run's card (`RunChangesCard`).
struct IPadRunReviewCard: View {
    @EnvironmentObject private var model: IPadModel
    let review: RunReview
    let session: ChatSession

    var body: some View {
        RunChangesCard(review: review, session: session, model: model, actions: .init(
            openDiff: { model.openLink($0, placement: $1, from: session.id) },
            openFile: { model.openHostFile($0.path, line: $0.hunks.first?.focusLine ?? 1, in: session.place, placement: $1) },
            showInChanges: model.git == nil ? nil : { model.showWorkingChanges(of: $0, from: session.id) },
            stopReview: { model.stopHostReview(review.id, in: session.id) },
            answerReview: { model.answerReviewApproval(review.id, $0, $1) }
        )) {
            reviewButton
        } reply: {
            IPadChatReply(text: $0)
        }
    }

    private var reviewButton: some View {
        RunReviewButton(
            isChatFinished: session.isFinished,
            avoiding: AgentModelStore.ReviewModelChoice(provider: session.provider, model: model.chatModel(session).option.value),
            scope: model.chatModelScope(session)
        ) { choice, sendsBack in
            if sendsBack {
                model.startHostReview(review, in: session.id, provider: choice.provider, model: choice.model,
                                      autoApproveCommands: AgentModelStore.shared.reviewInAutoApproveCommands)
            } else {
                model.reviewRunChanges(review, in: session.id, provider: choice.provider, model: choice.model.value)
            }
        }
        .task {
            // The host's own models, asked for once per chat instead of by every card in it.
            if session.reviews.last?.id == review.id { model.refreshHostModels(for: session, allProviders: true) }
        }
    }
}

/// One changed file's diff, with arrows to the reply's other files.
struct IPadRunDiff: View {
    @EnvironmentObject private var model: IPadModel
    let ref: SmartEntry.RunDiffRef
    let entryID: SmartEntry.ID

    var body: some View {
        if let session = model.chats.session(ref.chatID),
           let review = session.reviews.first(where: { $0.id == ref.reviewID }),
           let index = review.changes.firstIndex(where: { $0.path == ref.path }) {
            VStack(spacing: 0) {
                RunDiffHeader(review: review, index: index, session: session, model: model) {
                    show(review.changes[$0])
                } openFile: {
                    model.openHostFile($0.path, line: $0.hunks.first?.focusLine ?? 1, in: session.place, placement: $1)
                }
                Divider()
                ChangeDiffDocument(change: review.changes[index]) {
                    DiffDocumentView(document: $0, prefersSplit: model.settings.string(for: .editorDiffLayout) != "unified")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            ContentUnavailableView("Change Unavailable", systemImage: "plusminus")
        }
    }

    private func show(_ change: RunFileChange) {
        model.showInPlace(.runDiff(chatID: ref.chatID, reviewID: ref.reviewID, path: change.path), replacing: entryID)
    }
}
#endif
