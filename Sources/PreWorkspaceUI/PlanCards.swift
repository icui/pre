import EditorCore
import SwiftUI

/// Plan changes an agent proposed: one row per change with Accept and Reject, shown in the chat
/// that proposed them and, while pending, in the Plan entry.
public struct PlanProposalCard: View {
    @ObservedObject var plan: PlanModel
    let proposal: PlanProposal
    /// In the Plan entry, name the chat it came from.
    let showsSource: Bool

    public init(plan: PlanModel, proposal: PlanProposal, showsSource: Bool = false) {
        self.plan = plan
        self.proposal = proposal
        self.showsSource = showsSource
    }

    public var body: some View {
        PlanReviewCard(proposal: proposal, plan: plan.document, title: title) { plan.answer(proposal.id, item: $0, accept: $1) }
            .buttonStyle(.bordered)
            .paneCardSurface(cornerRadius: 8)
    }

    private var title: String {
        let agent = ChatProvider(rawValue: proposal.agent)?.displayName ?? proposal.actor.displayName
        guard showsSource, let chat = proposal.chatID.flatMap({ plan.host?.chats.session($0) }) else {
            return "\(agent) proposed plan changes"
        }
        return "\(agent) proposed plan changes in “\(chat.title)”"
    }
}

private struct PlanReviewCard: View {
    let proposal: PlanProposal
    let plan: PlanDocument?
    let title: String
    let answer: (Int?, Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    heading.lineLimit(1)
                    Spacer(minLength: 8)
                    answerAll
                }
                VStack(alignment: .leading, spacing: 8) {
                    heading
                    HStack(spacing: 8) { answerAll }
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

    private var heading: some View {
        Label(title, systemImage: "list.bullet.clipboard")
            .font(.callout.weight(.semibold))
    }

    @ViewBuilder
    private var answerAll: some View {
        if proposal.pendingItems.count > 1 {
            Button("Reject All") { answer(nil, false) }.controlSize(.small)
            Button("Accept All") { answer(nil, true) }.controlSize(.small)
                .disabled(plan == nil)
        }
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

struct PlanStepLabel: View {
    let step: PlanStep
    let isNext: Bool
    let docCount: Int
    let chatCount: Int

    var body: some View {
        let blockerCount = step.blockerStepIDs.count
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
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
                    PlanPill("Next", color: .accentColor)
                }
                if step.status == .blocked {
                    PlanPill(blockerCount > 0 ? "Blocked (\(blockerCount))" : "Blocked", color: .orange)
                } else if blockerCount > 0 {
                    PlanPill("Depends on \(blockerCount)", color: .secondary)
                }
                if step.priority != .normal {
                    PlanPill(step.priority.displayName, color: .secondary)
                }
                if docCount > 0 { count(docCount, "doc.text", docCount == 1 ? "linked doc" : "linked docs") }
                if chatCount > 0 { count(chatCount, "bubble.left", chatCount == 1 ? "chat" : "chats") }
            }
        }
    }
}

private extension PlanStepLabel {
    /// Not a `Label`, whose icon takes a list's icon column on iPad.
    func count(_ count: Int, _ symbol: String, _ name: String) -> some View {
        HStack(spacing: 2) {
            Image(systemName: symbol)
            Text("\(count)")
        }
        .font(.caption2)
        .foregroundStyle(.paneSecondary)
        .accessibilityElement()
        .accessibilityLabel("\(count) \(name)")
    }
}

/// Marks a chat's step done once its turn finished, with an optional log entry taken from the reply.
/// The menu asks the agent to check and propose it instead.
public struct PlanStepDoneButton: View {
    @ObservedObject var plan: PlanModel
    let step: PlanStep
    let session: ChatSession
    /// Nil when the agent has no plan tools.
    let askAgent: (() -> Void)?

    @MainActor private final class Draft: ObservableObject {
        @Published var isEditing = false
        @Published var log = ""
        @Published var problem: String?
    }
    @StateObject private var draft = Draft()

    public init(plan: PlanModel, step: PlanStep, session: ChatSession, askAgent: (() -> Void)?) {
        self.plan = plan
        self.step = step
        self.session = session
        self.askAgent = askAgent
    }

    /// Files the last turn changed.
    private var paths: [String] {
        guard let review = session.reviews.last, let anchor = review.afterMessageID,
              session.messages.reversed().prefix(while: { $0.role != .user }).contains(where: { $0.id == anchor })
        else { return [] }
        return review.changes.map(\.path)
    }

    public var body: some View {
        Menu {
            Button { askAgent?() } label: {
                Text("Ask Agent to Check and Propose…")
                Text("Sends a message to \(session.provider.displayName) and uses tokens.")
            }
            .disabled(askAgent == nil)
        } label: {
            Label("Mark Step \(step.id) Done…", systemImage: "checkmark.circle")
        } primaryAction: {
            let reply = session.messages.last { $0.role == .assistant }
            draft.log = reply.map { VoiceReplyExtraction.extract(from: $0.text).visible } ?? ""
            draft.problem = nil
            draft.isEditing = true
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .fixedSize()
        .help("Mark the step done, with an optional log entry. Use the arrow to ask the agent to check this step.")
        .sheet(isPresented: $draft.isEditing) {
            NavigationStack {
                Form {
                    Section { Text(step.title).lineLimit(3) }
                    Section {
                        PlanLogEditor(text: $draft.log)
                    } header: {
                        Text("Log Entry (Optional)")
                    } footer: {
                        Text(draft.problem ?? "Leave the log empty to mark the step done without an entry.")
                            .foregroundStyle(draft.problem == nil ? Color.paneSecondary : .red)
                    }
                    if !paths.isEmpty {
                        DisclosureGroup("Changed Files (\(paths.count))") {
                            ForEach(paths, id: \.self) { Text($0).font(.callout.monospaced()).textSelection(.enabled) }
                        }
                    }
                }
                .formStyle(.grouped)
                .navigationTitle("Mark Step \(step.id) Done?")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { draft.isEditing = false } }
                    ToolbarItem(placement: .confirmationAction) { Button("Mark Done", action: markDone) }
                }
            }
            #if os(macOS)
            .frame(width: 560, height: 460)
            #endif
        }
    }

    private func markDone() {
        guard let current = plan.host?.chats.session(session.id), plan.stepToMarkDone(in: current)?.id == step.id else {
            draft.problem = "The chat or step changed. Close this draft and check the step."
            return
        }
        var operations: [PlanOperation] = [.setStepStatus(id: step.id, status: .done)]
        if !draft.log.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            operations.append(.addLogEntry(title: step.title, stepIDs: [step.id], body: draft.log))
        }
        if plan.apply(operations, label: "Mark Step \(step.id) Done") { draft.isEditing = false }
    }
}

private struct PlanLogEditor: View {
    @Binding var text: String

    var body: some View {
        TextEditor(text: $text)
            .font(.body)
            .scrollContentBackground(.hidden)
            .frame(height: 200)
            .accessibilityLabel("Log entry")
    }
}
