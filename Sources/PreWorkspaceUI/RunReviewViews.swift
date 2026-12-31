import EditorCore
import SwiftUI

/// The Review button on a run's card, shared by Mac and iPad: reviews with the last model used, or
/// with one picked from its menu.
public struct RunReviewButton: View {
    public typealias Choice = (provider: ChatProvider, model: AgentModelOption)

    @ObservedObject private var models = AgentModelStore.shared
    @StateObject private var state = ButtonState()
    let isChatFinished: Bool
    /// The chat's own model, which isn't preselected.
    let avoiding: AgentModelStore.ReviewModelChoice?
    let scope: AgentModelCatalogScope
    /// `sendsBack` runs the review on the card instead of opening a Plan chat.
    let review: (_ choice: Choice, _ sendsBack: Bool) -> Void

    private final class ButtonState: ObservableObject {
        @Published var explicit: AgentModelStore.ReviewModelChoice?
    }

    public init(isChatFinished: Bool, avoiding: AgentModelStore.ReviewModelChoice?, scope: AgentModelCatalogScope = .local,
                review: @escaping (_ choice: Choice, _ sendsBack: Bool) -> Void) {
        self.isChatFinished = isChatFinished
        self.avoiding = avoiding
        self.scope = scope
        self.review = review
    }

    private static let providers: [ChatProvider] = [.claude, .codex, .antigravity]

    private var sendsBack: Bool { !isChatFinished && models.reviewInAutoSendBack }

    private func visibleModels(_ provider: ChatProvider) -> [AgentModelOption] {
        models.models(for: provider, scope: scope).filter { models.shows($0, for: provider) }
    }

    private func run(_ choice: Choice) {
        models.setReviewInSelection(provider: choice.provider, model: choice.model.value)
        review(choice, sendsBack)
    }

    private func help(_ selection: Choice?) -> String {
        guard let selection else { return "Choose a model to review this run’s changes" }
        let target = selection.model.isDefault
            ? selection.provider.shortName
            : "\(selection.provider.shortName) · \(selection.model.displayName)"
        return sendsBack ? "Review in \(target) and auto-send findings back to this chat"
            : "Open a Plan chat in \(target) to review this run’s changes"
    }

    public var body: some View {
        let selection = models.reviewInSelection(avoiding: avoiding, explicit: state.explicit, scope: scope)
        Group {
            if let selection {
                #if os(iOS)
                // iPadOS has no split button, so the arrow is its own menu, without a background.
                HStack(spacing: 0) {
                    Button { run(selection) } label: { label(selection) }
                    Menu { menuItems } label: {
                        Image(systemName: "chevron.down")
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Review Options")
                }
                #else
                Menu { menuItems } label: { label(selection) } primaryAction: { run(selection) }
                #endif
            } else {
                Menu { menuItems } label: { label(nil) }
            }
        }
        .menuStyle(.button)
        .fixedSize()
        .disabled(selection == nil && Self.providers.allSatisfy { visibleModels($0).isEmpty })
        .help(help(selection))
        .accessibilityIdentifier("PreRunReviewButton")
    }

    private func label(_ selection: Choice?) -> some View {
        Text(selection.map { "Review · \(ChatModelLabel.label($0.model, nil, $0.provider))" } ?? "Review")
            .lineLimit(1)
            .truncationMode(.tail)
    }

    @ViewBuilder
    private var menuItems: some View {
        if !isChatFinished {
            Toggle("Auto-send back to this chat", isOn: $models.reviewInAutoSendBack)
            Toggle("Auto-approve commands", isOn: $models.reviewInAutoApproveCommands)
                .disabled(!models.reviewInAutoSendBack)
            Divider()
        }
        ForEach(Self.providers, id: \.self) { provider in
            let choices = visibleModels(provider)
            if !choices.isEmpty {
                Section(provider.shortName) {
                    ForEach(choices) { model in
                        Button(model.displayName) {
                            state.explicit = AgentModelStore.ReviewModelChoice(provider: provider, model: model.value)
                            run((provider, model))
                        }
                    }
                }
            }
        }
    }
}

/// An inline review on a run's card: its progress, questions and findings, shared by Mac and iPad.
/// `reply` draws the findings' Markdown.
public struct RunAgentReviewSection<Reply: View>: View {
    @StateObject private var state = SectionState()
    let agentReview: RunAgentReview
    let approval: AgentApprovalRequest?
    let isChatFinished: Bool
    /// Why a review on a host can’t be followed now, and Retry.
    let interruption: (problem: String, retry: () -> Void)?
    let stop: () -> Void
    let sendToChat: () -> Void
    let answer: (AgentApprovalRequest, AgentApprovalDecision) -> Void
    let reply: (String) -> Reply

    private final class SectionState: ObservableObject {
        @Published var isExpanded = true
    }

    public init(_ agentReview: RunAgentReview, approval: AgentApprovalRequest?, isChatFinished: Bool,
                interruption: (problem: String, retry: () -> Void)? = nil, stop: @escaping () -> Void,
                sendToChat: @escaping () -> Void, answer: @escaping (AgentApprovalRequest, AgentApprovalDecision) -> Void,
                @ViewBuilder reply: @escaping (String) -> Reply) {
        self.agentReview = agentReview
        self.approval = approval
        self.isChatFinished = isChatFinished
        self.interruption = interruption
        self.stop = stop
        self.sendToChat = sendToChat
        self.answer = answer
        self.reply = reply
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button { state.isExpanded.toggle() } label: { header.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                Spacer(minLength: 8)
                if agentReview.status == .running {
                    Button("Stop", action: stop).controlSize(.small)
                } else if !isChatFinished, !agentReview.sentBack,
                          !agentReview.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("Send to Chat", action: sendToChat).controlSize(.small)
                }
            }
            if state.isExpanded { details }
        }
        // A new review on the same card opens again.
        .onChange(of: agentReview.id) { state.isExpanded = true }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: state.isExpanded ? "chevron.down" : "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.paneSecondary)
                .frame(width: 10)
            statusIcon
            Text(title)
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .truncationMode(.tail)
            if let activity = agentReview.activity, !activity.isEmpty, agentReview.status == .running {
                Text(activity)
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else if agentReview.sentBack {
                Text("Sent to chat")
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
            }
        }
    }

    @ViewBuilder
    private var details: some View {
        if let interruption {
            HStack(spacing: 8) {
                Label(interruption.problem, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Retry", action: interruption.retry).controlSize(.small)
            }
            .padding(.leading, 16)
        }
        if let approval {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised")
                    .foregroundStyle(.orange)
                Text("\(approval.toolName): \(approval.summary)")
                    .font(.caption)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Allow") { answer(approval, .approveOnce) }
                    .controlSize(.small)
                Button("Deny") { answer(approval, .deny) }
                    .controlSize(.small)
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.orange.opacity(0.08)))
        }
        if !agentReview.text.isEmpty {
            reply(agentReview.text)
                .padding(.leading, 16)
        } else if agentReview.status == .running, interruption == nil {
            Text("Waiting for review…")
                .font(.caption)
                .foregroundStyle(.paneSecondary)
                .padding(.leading, 16)
        }
        if agentReview.status == .failed, let error = agentReview.error, !error.isEmpty {
            Text(error)
                .font(.caption)
                .foregroundStyle(.red)
                .padding(.leading, 16)
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch agentReview.status {
        case .running:
            ProgressView().controlSize(.mini)
        case .completed:
            Image(systemName: "checkmark.circle").foregroundStyle(.green)
        case .stopped:
            Image(systemName: "stop.circle").foregroundStyle(.paneSecondary)
        case .failed:
            Image(systemName: "xmark.octagon").foregroundStyle(.red)
        }
    }

    private var title: String {
        switch agentReview.status {
        case .running: "Reviewing in \(agentReview.modelName)…"
        case .completed: "Review · \(agentReview.modelName)"
        case .stopped: "Review stopped · \(agentReview.modelName)"
        case .failed: "Review failed · \(agentReview.modelName)"
        }
    }
}
