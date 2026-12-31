#if os(iOS)
import EditorCore
import PreHostClient
import PreHostUI
import PreWorkspaceUI
import SwiftUI

/// Reviews of a run's changes by another model, on the host and branch the run worked on.
extension IPadModel {
    private func reviewAttachment(_ review: RunReview, in session: ChatSession) -> ChatAttachment {
        .runChanges(review, replies: session.finalReplies(for: review))
    }

    /// Opens a Plan chat with the chosen model and the run's changes attached, ready to send.
    func reviewRunChanges(_ review: RunReview, in id: String, provider: ChatProvider, model: String) {
        guard let session = chats.session(id) else { return }
        let chat = addChat(provider: provider, permission: .plan)
        chats.update(chat.id) {
            $0.place = session.place
            // About this branch, so a send that fails must not move it to another one.
            $0.place?.isFixed = true
            $0.model = model
        }
        chatText[chat.id] = RunReview.reviewPrompt
        pin(reviewAttachment(review, in: session), to: chat.id)
        openFromView(chat.entry)
    }

    func answerReviewApproval(_ reviewID: UUID, _ request: AgentApprovalRequest, _ decision: AgentApprovalDecision) {
        guard reviewControls[reviewID]?.answer(request.id, decision) == true else { return }
        if reviewApprovals[reviewID]?.id == request.id { reviewApprovals[reviewID] = nil }
    }

    /// Sends the findings to the chat they're about, after its running reply if there is one.
    func sendAutoReviewToChat(_ reviewID: UUID, in id: String) {
        guard let session = chats.session(id), !session.isFinished,
              let draft = session.reviews.first(where: { $0.id == reviewID })?.agentReview?
                .feedback(permission: session.permission, skills: sendableSkills(session)) else { return }
        chats.update(id) {
            $0.updateAgentReview(in: reviewID) { $0.sentBack = true }
            $0.queue.append(draft)
        }
        advanceChat(id)
        saveChats()
    }
}
#endif
