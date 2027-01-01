import PreWorkspaceUI
import AppKit
import EditorCore
import SwiftUI

extension WorkspaceWindowModel {
    /// The chat ID in the focused pane or popup, if any.
    var activeChatID: SmartEntry.ID? {
        guard let id = area.activeEntry, entry(id: id)?.kind == .chat, chats.session(id) != nil else { return nil }
        return id
    }

    /// The navigator of the chat in the focused pane or popup, for Find and the prompt commands.
    var activeChatNavigator: ChatNavigator? {
        guard let id = activeChatID else { return nil }
        return chatComposer(for: id).navigator
    }
}

/// Header toolbar button shown while Claude runs background commands or agents: their count, and
/// a popover listing them.
struct ChatBackgroundTasksButton: View {
    let tasks: [String]

    @MainActor
    private final class PopoverState: ObservableObject {
        @Published var isPresented = false
    }

    @StateObject private var popover = PopoverState()

    var body: some View {
        if !tasks.isEmpty {
            let title = tasks.count == 1 ? "1 background task running" : "\(tasks.count) background tasks running"
            Button {
                popover.isPresented.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "clock")
                    Text("\(tasks.count)").font(.callout).monospacedDigit()
                }
            }
            .buttonStyle(FlatToolbarButtonStyle(isSelected: popover.isPresented, flexibleWidth: true))
            .fixedSize()
            .help(title)
            .accessibilityLabel(title)
            .accessibilityIdentifier("PreChatBackgroundTasksButton")
            .popover(isPresented: $popover.isPresented, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(tasks.count == 1 ? "Background Task" : "Background Tasks").font(.headline)
                    ForEach(Array(tasks.enumerated()), id: \.offset) { _, task in
                        Label(task, systemImage: "clock")
                            .font(.callout)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("Claude reports back here when the work is done.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(width: 300, alignment: .leading)
            }
        }
    }
}

/// Header toolbar button opening `ChatOutlinePopover`: unresolved reviews/proposals/requests and
/// a scannable, filterable list of user prompts with current-position tracking and quick jumps.
struct ChatOutlineButton: View {
    @ObservedObject var window: WorkspaceWindowModel
    let session: ChatSession

    @MainActor
    private final class PopoverState: ObservableObject {
        @Published var isPresented = false
    }

    @StateObject private var popover = PopoverState()

    var body: some View {
        let promptCount = session.messages.count { $0.role == .user }
        let unreviewedCount = session.reviews.count { !$0.isReviewed }
        let pendingProposalCount = window.plan.pendingProposals(chatID: session.id).count
        let urgentCount = session.run.pendingApprovals.count + session.run.pendingUserInputs.count
        let attentionCount = urgentCount + pendingProposalCount + unreviewedCount
        let isEmpty = promptCount == 0 && attentionCount == 0

        Button {
            popover.isPresented.toggle()
        } label: {
            Image(systemName: "list.bullet")
                .overlay(alignment: .topTrailing) {
                    if attentionCount > 0 {
                        Circle()
                            .fill(urgentCount > 0 ? Color.orange : Color.accentColor)
                            .frame(width: 6, height: 6)
                            .offset(x: 4, y: -3)
                            .allowsHitTesting(false)
                    }
                }
        }
        .buttonStyle(FlatToolbarButtonStyle(isSelected: popover.isPresented))
        .disabled(isEmpty)
        .fixedSize()
        .accessibilityLabel("Chat Outline")
        .accessibilityIdentifier("PreChatOutlineButton")
        .help(Self.helpText(prompts: promptCount, unreviewed: unreviewedCount,
                            proposals: pendingProposalCount, urgent: urgentCount))
        .popover(isPresented: $popover.isPresented, arrowEdge: .bottom) {
            ChatOutlinePopover(
                window: window,
                session: session,
                navigator: window.chatComposer(for: session.id).navigator
            ) {
                popover.isPresented = false
            }
        }
    }

    private static func helpText(prompts: Int, unreviewed: Int, proposals: Int, urgent: Int) -> String {
        var parts: [String] = []
        if prompts > 0 { parts.append(prompts == 1 ? "1 prompt" : "\(prompts) prompts") }
        if urgent > 0 { parts.append(urgent == 1 ? "1 waiting for you" : "\(urgent) waiting for you") }
        if proposals > 0 { parts.append(proposals == 1 ? "1 proposal" : "\(proposals) proposals") }
        if unreviewed > 0 { parts.append(unreviewed == 1 ? "1 unreviewed" : "\(unreviewed) unreviewed") }
        return parts.isEmpty ? "Chat Outline" : "Chat Outline · " + parts.joined(separator: ", ")
    }
}

@MainActor
private final class OutlinePopoverState: ObservableObject {
    @Published var query = ""
}

private struct ChatOutlinePopover: View {
    @ObservedObject var window: WorkspaceWindowModel
    let session: ChatSession
    @ObservedObject var navigator: ChatNavigator
    let dismiss: () -> Void
    @StateObject private var state = OutlinePopoverState()

    var body: some View {
        let prompts = ChatTranscript.prompts(in: session.messages, reviews: session.reviews)
        let currentPromptID = ChatTranscript.currentPromptID(
            topItem: navigator.topItemID,
            following: navigator.following,
            in: session.messages
        )
        let unreviewedReviews = session.reviews.filter { !$0.isReviewed }
        let pendingProposals = window.plan.pendingProposals(chatID: session.id)
        let pendingApprovals = session.run.pendingApprovals
        let pendingQuestions = session.run.pendingUserInputs
        let attentionCount = pendingApprovals.count + pendingQuestions.count + pendingProposals.count + unreviewedReviews.count
        let trimmedQuery = state.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filteredPrompts = trimmedQuery.isEmpty ? prompts : prompts.filter { prompt in
            prompt.text.localizedCaseInsensitiveContains(trimmedQuery)
                || prompt.attachmentTitles.contains { $0.localizedCaseInsensitiveContains(trimmedQuery) }
        }
        let showAttention = trimmedQuery.isEmpty && attentionCount > 0

        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                if showAttention {
                    sectionHeader("Needs Attention")
                    ForEach(pendingApprovals, id: \.id) { request in
                        ChatOutlineAttentionRow(
                            symbol: "hand.raised",
                            tint: .orange,
                            title: ChatApprovalCard.approvalTitle(request),
                            subtitle: request.summary
                        ) {
                            navigator.jumpToApproval(id: request.id)
                            dismiss()
                        }
                    }
                    ForEach(pendingQuestions) { request in
                        ChatOutlineAttentionRow(
                            symbol: "questionmark.circle",
                            tint: .orange,
                            title: request.title?.isEmpty == false ? request.title! : "Question waiting",
                            subtitle: request.questions.first?.question ?? ""
                        ) {
                            navigator.jumpToUserInput(id: request.id)
                            dismiss()
                        }
                    }
                    ForEach(pendingProposals) { proposal in
                        let pendingCount = proposal.pendingItems.count
                        ChatOutlineAttentionRow(
                            symbol: "list.bullet.clipboard",
                            tint: .accentColor,
                            title: proposal.summary.isEmpty ? "Plan proposal" : proposal.summary,
                            subtitle: pendingCount == 1 ? "1 pending plan change" : "\(pendingCount) pending plan changes"
                        ) {
                            navigator.jumpToProposal(id: proposal.id)
                            dismiss()
                        }
                    }
                    ForEach(unreviewedReviews) { review in
                        ChatOutlineAttentionRow(
                            symbol: "plus.forwardslash.minus",
                            tint: .accentColor,
                            title: review.changes.count == 1 ? "Changed 1 file" : "Changed \(review.changes.count) files",
                            subtitle: Self.reviewSubtitle(review)
                        ) {
                            navigator.jumpToReview(id: review.id)
                            dismiss()
                        }
                    }
                    if !prompts.isEmpty {
                        Divider()
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                    }
                }

                if !prompts.isEmpty {
                    if showAttention {
                        sectionHeader("Prompts")
                    }
                    if filteredPrompts.isEmpty {
                        VStack(spacing: 8) {
                            Text("No matching prompts")
                                .font(.callout)
                                .foregroundStyle(.paneSecondary)
                            if !trimmedQuery.isEmpty {
                                Button("Search entire chat for “\(trimmedQuery)”") {
                                    dismiss()
                                    navigator.showFind(query: trimmedQuery)
                                }
                                .buttonStyle(.link)
                                .font(.callout)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                    } else {
                        ForEach(filteredPrompts) { prompt in
                            ChatOutlinePromptRow(
                                prompt: prompt,
                                isCurrent: prompt.id == currentPromptID
                            ) {
                                navigator.jumpToPrompt(id: prompt.id)
                                dismiss()
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
        }
        .contentMargins(.top, 6, for: .scrollContent)
        .contentMargins(.bottom, 6, for: .scrollContent)
        .scrollEdgeEffectStyle(.soft, for: .vertical)
        .safeAreaBar(edge: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Outline")
                        .font(.headline)
                    Spacer()
                    Text(Self.headerSummary(
                        prompts: prompts.count,
                        filtered: trimmedQuery.isEmpty ? nil : filteredPrompts.count,
                        attention: attentionCount
                    ))
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                }
                if prompts.count >= 5 {
                    TextField("Filter prompts…", text: $state.query)
                        .paneTextField()
                        .onSubmit {
                            if let first = filteredPrompts.first {
                                navigator.jumpToPrompt(id: first.id)
                                dismiss()
                            } else if !trimmedQuery.isEmpty {
                                dismiss()
                                navigator.showFind(query: trimmedQuery)
                            }
                        }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 8)
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            HStack(spacing: 4) {
                ChatOutlineFooterButton(title: "Top", symbol: "arrow.up.to.line", helpText: "Jump to start of chat") {
                    navigator.jumpToTop()
                    dismiss()
                }
                ChatOutlineFooterButton(title: "Latest", symbol: "arrow.down.to.line", helpText: "Jump to latest message") {
                    navigator.jumpToLatest()
                    dismiss()
                }
                Spacer()
                ChatOutlineFooterButton(
                    title: "Find",
                    symbol: "magnifyingglass",
                    helpText: trimmedQuery.isEmpty ? "Find in Chat (⌘F)" : "Find “\(trimmedQuery)” in Chat"
                ) {
                    dismiss()
                    navigator.showFind(query: trimmedQuery.isEmpty ? nil : trimmedQuery)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
        }
        .frame(width: 340)
        .frame(maxHeight: 440)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.paneSecondary)
            .padding(.horizontal, 8)
            .padding(.top, 2)
            .padding(.bottom, 3)
    }

    private static func headerSummary(prompts: Int, filtered: Int?, attention: Int) -> String {
        if let filtered {
            return "\(filtered) of \(prompts)"
        }
        var parts: [String] = []
        if prompts > 0 { parts.append(prompts == 1 ? "1 prompt" : "\(prompts) prompts") }
        if attention > 0 { parts.append("\(attention) unresolved") }
        return parts.joined(separator: " · ")
    }

    private static func reviewSubtitle(_ review: RunReview) -> String {
        let names = review.changes.prefix(2).map { ($0.path as NSString).lastPathComponent }
        var fileText = names.joined(separator: ", ")
        if review.changes.count > 2 { fileText += " +\(review.changes.count - 2)" }
        let added = review.changes.reduce(0) { $0 + $1.added }
        let removed = review.changes.reduce(0) { $0 + $1.removed }
        if added > 0 || removed > 0 {
            return "\(fileText) · +\(added) -\(removed)"
        }
        return fileText
    }
}

private struct ChatOutlineAttentionRow: View {
    let symbol: String
    let tint: Color
    let title: String
    let subtitle: String
    let action: () -> Void
    @StateObject private var hover = HoverState()

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: 18, height: 18, alignment: .center)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.paneSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background {
                RoundedRectangle(cornerRadius: 6)
                    .fill(hover.isHovering ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear))
            }
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovering = $0 }
    }
}

private struct ChatOutlinePromptRow: View {
    let prompt: ChatTranscript.PromptSummary
    let isCurrent: Bool
    let action: () -> Void
    @StateObject private var hover = HoverState()

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 8) {
                Text("\(prompt.index)")
                    .font(.system(size: 11, weight: isCurrent ? .semibold : .regular, design: .monospaced))
                    .foregroundStyle(isCurrent ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.paneTertiary))
                    .frame(width: 20, alignment: .trailing)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 3) {
                    Text(prompt.text)
                        .font(.callout.weight(isCurrent ? .medium : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if !prompt.attachmentTitles.isEmpty || prompt.changedFileCount > 0 {
                        HStack(spacing: 8) {
                            if let first = prompt.attachmentTitles.first {
                                let extra = prompt.attachmentTitles.count - 1
                                HStack(spacing: 3) {
                                    Image(systemName: "paperclip")
                                    Text(extra > 0 ? "\(first) +\(extra)" : first)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                .foregroundStyle(.paneSecondary)
                            }
                            if prompt.changedFileCount > 0 {
                                HStack(spacing: 3) {
                                    Image(systemName: prompt.hasUnreviewedChanges ? "plus.forwardslash.minus" : "checkmark.circle")
                                    Text(prompt.changedFileCount == 1 ? "1 file" : "\(prompt.changedFileCount) files")
                                }
                                .foregroundStyle(prompt.hasUnreviewedChanges ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.paneSecondary))
                            }
                        }
                        .font(.caption)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background {
                RoundedRectangle(cornerRadius: 6)
                    .fill(hover.isHovering ? AnyShapeStyle(.fill.tertiary)
                          : isCurrent ? AnyShapeStyle(.fill.quaternary)
                          : AnyShapeStyle(.clear))
            }
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovering = $0 }
        .accessibilityLabel("Prompt \(prompt.index): \(prompt.text)")
    }
}

/// Small icon-and-title footer button for outline-style popovers (chat Outline, PR review comments).
struct ChatOutlineFooterButton: View {
    let title: String
    let symbol: String
    let helpText: String
    let action: () -> Void
    @StateObject private var hover = HoverState()

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .medium))
                Text(title)
                    .font(.caption)
            }
            .foregroundStyle(.paneSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background {
                RoundedRectangle(cornerRadius: 5)
                    .fill(hover.isHovering ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear))
            }
            .contentShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovering = $0 }
        .help(helpText)
    }
}
