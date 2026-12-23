import EditorCore
import PreWorkspaceUI
import SwiftUI

/// Plan changes an agent proposed through `pre-mcp` (step 19h): one row per operation with
/// Accept and Reject, shown in the proposing chat and, while pending, at the top of the Plan pane.
struct PlanProposalCard: View {
    @ObservedObject var window: WorkspaceWindowModel
    let proposal: PlanProposal
    /// In the Plan pane, name the chat it came from.
    var showsSource = false

    var body: some View {
        let _ = window.planMutationRevision
        PlanReviewCard(proposal: proposal, plan: window.projectPlan, title: title) { item, accept in
            if let item {
                if accept { window.acceptPlanProposal(proposal.id, item: item) }
                else { window.rejectPlanProposal(proposal.id, item: item) }
            } else {
                window.answerAllPlanProposal(proposal.id, accept: accept)
            }
        }
        .paneCardSurface(cornerRadius: 8)
    }

    private var title: String {
        let agent = ChatProvider(rawValue: proposal.agent)?.displayName ?? PlanActor.agent(proposal.agent).displayName
        guard showsSource, let chatID = proposal.chatID, let chat = window.chats.session(chatID) else {
            return "\(agent) proposed plan changes"
        }
        return "\(agent) proposed plan changes in “\(chat.title)”"
    }

}
