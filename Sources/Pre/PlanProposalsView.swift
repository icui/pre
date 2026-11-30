import EditorCore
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
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(title, systemImage: "list.bullet.clipboard")
                    .font(.callout.weight(.semibold))
                Spacer(minLength: 8)
                if proposal.pendingItems.count > 1 {
                    Button("Reject All") { window.answerAllPlanProposal(proposal.id, accept: false) }
                    Button("Accept All") { window.answerAllPlanProposal(proposal.id, accept: true) }
                        .disabled(window.projectPlan == nil)
                }
            }
            if !proposal.summary.isEmpty {
                Text(proposal.summary)
                    .font(.callout)
                    .foregroundStyle(.paneSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(proposal.items) { item in
                row(item)
            }
        }
        .padding(10)
        .paneCardSurface(cornerRadius: 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("PlanProposal-\(proposal.id)")
    }

    private var title: String {
        let agent = ChatProvider(rawValue: proposal.agent)?.displayName ?? PlanActor.agent(proposal.agent).displayName
        guard showsSource, let chatID = proposal.chatID, let chat = window.chats.session(chatID) else {
            return "\(agent) proposed plan changes"
        }
        return "\(agent) proposed plan changes in “\(chat.title)”"
    }

    @ViewBuilder
    private func row(_ item: PlanProposal.Item) -> some View {
        let outOfDate = item.state == .pending && window.projectPlan.map { proposal.isOutOfDate(item, in: $0) } == true
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(item.operation.proposalDescription)
                    .font(.callout)
                    .foregroundStyle(item.state == .rejected ? .paneSecondary : .primary)
                    .strikethrough(item.state == .rejected)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                switch item.state {
                case .accepted:
                    Label("Accepted", systemImage: "checkmark").font(.caption).foregroundStyle(.green)
                case .rejected:
                    Text("Rejected").font(.caption).foregroundStyle(.paneSecondary)
                case .pending:
                    if outOfDate {
                        Text("Out of date").font(.caption.weight(.medium)).foregroundStyle(.orange)
                    }
                    Button("Reject") { window.rejectPlanProposal(proposal.id, item: item.id) }
                        .controlSize(.small)
                    Button("Accept") { window.acceptPlanProposal(proposal.id, item: item.id) }
                        .controlSize(.small)
                        .disabled(outOfDate || window.projectPlan == nil)
                }
            }
            if let error = item.error, item.state == .pending, !outOfDate {
                Text(error).font(.caption).foregroundStyle(.red)
            } else if outOfDate {
                Text("The plan changed since this was proposed. Reject it, or ask the agent again.")
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
            }
        }
    }
}
