import EditorCore
import SwiftUI

public struct PlanReviewCard: View {
    let proposal: PlanProposal
    let plan: PlanDocument?
    let title: String
    let answer: (Int?, Bool) -> Void

    public init(proposal: PlanProposal, plan: PlanDocument?, title: String, answer: @escaping (Int?, Bool) -> Void) {
        self.proposal = proposal
        self.plan = plan
        self.title = title
        self.answer = answer
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(title, systemImage: "list.bullet.clipboard")
                    .font(.callout.weight(.semibold))
                Spacer(minLength: 8)
                if proposal.pendingItems.count > 1 {
                    Button("Reject All") { answer(nil, false) }
                    Button("Accept All") { answer(nil, true) }
                        .disabled(plan == nil)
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
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("PlanProposal-\(proposal.id)")
    }

    @ViewBuilder
    private func row(_ item: PlanProposal.Item) -> some View {
        let outOfDate = item.state == .pending && plan.map { proposal.isOutOfDate(item, in: $0) } == true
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
                    Button("Reject") { answer(item.id, false) }
                        .controlSize(.small)
                    Button("Accept") { answer(item.id, true) }
                        .controlSize(.small)
                        .disabled(outOfDate || plan == nil)
                }
            }
            if let detail = item.operation.proposalDetail {
                ProposalDetailText(text: detail, dimmed: item.state == .rejected)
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

/// The text an operation writes, so the person reads it before accepting. Long text starts at
/// three lines with Show More.
private struct ProposalDetailText: View {
    let text: String
    var dimmed = false
    /// `@State` needs the SwiftUI macro plugin, which the Command Line Tools lack.
    @MainActor private final class Expansion: ObservableObject { @Published var expanded = false }
    @StateObject private var expansion = Expansion()
    private var expanded: Bool { expansion.expanded }

    private var isLong: Bool { text.count > 240 || text.filter { $0 == "\n" }.count > 2 }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(text)
                .font(.caption)
                .foregroundStyle(.paneSecondary)
                .opacity(dimmed ? 0.6 : 1)
                .lineLimit(expanded ? nil : 3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if isLong {
                Button(expanded ? "Show Less" : "Show More") { expansion.expanded.toggle() }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
        }
        .padding(.leading, 8)
        .overlay(alignment: .leading) {
            Rectangle().fill(.quaternary).frame(width: 2)
        }
    }
}

public struct PlanStepLabel: View {
    let step: PlanStep
    let isNext: Bool
    let docCount: Int
    let chatCount: Int

    public init(step: PlanStep, isNext: Bool, docCount: Int, chatCount: Int = 0) {
        self.step = step
        self.isNext = isNext
        self.docCount = docCount
        self.chatCount = chatCount
    }

    public var body: some View {
        let blockerCount = step.blockerStepIDs.count
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Text(step.id)
                    .font(.caption.monospaced().weight(.medium))
                    .foregroundStyle(.paneSecondary)
                Text(step.title)
                    .font(.callout.weight(isNext ? .semibold : .regular))
                    .strikethrough(step.status == .done)
                    .lineLimit(2)
                Spacer(minLength: 4)
            }

            HStack(spacing: 6) {
                if isNext {
                    planPill("Next", color: .accentColor)
                }
                if step.status == .blocked {
                    planPill(blockerCount > 0 ? "Blocked (\(blockerCount))" : "Blocked", color: .orange)
                } else if blockerCount > 0 {
                    planPill("Depends on \(blockerCount)", color: .secondary)
                }
                if step.priority != .normal {
                    planPill(step.priority.displayName, color: .secondary)
                }
                if docCount > 0 {
                    Label("\(docCount)", systemImage: "doc.text")
                        .font(.caption2)
                        .foregroundStyle(.paneSecondary)
                }
                if chatCount > 0 {
                    Label("\(chatCount)", systemImage: "bubble.left")
                        .font(.caption2)
                        .foregroundStyle(.paneSecondary)
                }
            }
        }
    }
}

private func planPill(_ text: String, color: Color) -> some View {
    Text(text)
        .font(.caption2.weight(.medium))
        .padding(.horizontal, 6)
        .padding(.vertical, 1)
        .background(color.opacity(0.15), in: Capsule())
        .foregroundStyle(color)
}
