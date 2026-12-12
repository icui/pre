import AppKit
import EditorCore
import SwiftUI

/// Where a chat is scrolled and what it's searching for. Owned by the chat's composer, so it
/// outlives the view: switching to another entry and back keeps the position and the find bar.
/// It drives the editor's find bar (`EditorFindBar`) for Find in Chat, without Replace.
@MainActor
final class ChatNavigator: ObservableObject, FindBarController {
    /// True while the view is at the bottom, so streaming output keeps it there. Scrolling up
    /// turns it off; reaching the bottom again (or Jump to Latest, or sending) turns it back on.
    @Published var following = true
    /// Conversation messages when `following` turned off, to tell whether anything new arrived.
    var seenCount = 0
    /// True while a trackpad or mouse scroll is under way, so streaming output doesn't fight it.
    var userScrolling = false
    /// The transcript item at the top of the view, for prompt jumps and restoring the position.
    var topItemID: UUID?
    /// Expanded groups of tool calls, by the group's id.
    @Published var expandedGroups: Set<UUID> = []

    enum PromptJump {
        case step(forward: Bool)
        case message(UUID)
        case review(UUID)
        case proposal(String)
        case approval(String)
        case userInput(String)
        case top
        case latest
    }

    @Published private(set) var promptJumpRequest = 0
    private(set) var promptJump: PromptJump = .step(forward: false)

    let findState = EditorFindState()
    var supportsReplace: Bool { false }
    /// The message holding each match in `findState.matches`, in transcript order.
    private(set) var matchMessages: [UUID] = []
    /// Bumped to scroll the current match into view.
    @Published private(set) var findScrollRequest = 0
    /// The chat's messages, supplied by the view.
    var messages: () -> [ChatMessage] = { [] }

    /// The message holding the current match.
    var activeMatchMessage: UUID? {
        findState.activeMatchIndex.flatMap { matchMessages.indices.contains($0) ? matchMessages[$0] : nil }
    }

    /// How far into its message the current match starts, from 0 (start) to 1 (end), so a jump
    /// can land on the match inside a long reply rather than at the reply's top.
    var activeMatchFraction: Double {
        guard let index = findState.activeMatchIndex, findState.matches.indices.contains(index),
              let id = activeMatchMessage, let message = messages().first(where: { $0.id == id }) else { return 0 }
        let length = (message.visibleText as NSString).length
        return length > 0 ? min(1, Double(findState.matches[index].location) / Double(length)) : 0
    }

    /// What the transcript highlights: the query and options while the find bar is open.
    var highlight: ChatFindHighlight? {
        guard findState.isPresented, !findState.queryText.isEmpty, findState.errorMessage == nil else { return nil }
        return ChatFindHighlight(pattern: findState.queryText, options: findState.options)
    }

    func jumpToPrompt(forward: Bool) {
        promptJump = .step(forward: forward)
        promptJumpRequest += 1
    }

    func jumpToPrompt(id: UUID) {
        promptJump = .message(id)
        promptJumpRequest += 1
    }

    func jumpToReview(id: UUID) {
        promptJump = .review(id)
        promptJumpRequest += 1
    }

    func jumpToProposal(id: String) {
        promptJump = .proposal(id)
        promptJumpRequest += 1
    }

    func jumpToApproval(id: String) {
        promptJump = .approval(id)
        promptJumpRequest += 1
    }

    func jumpToUserInput(id: String) {
        promptJump = .userInput(id)
        promptJumpRequest += 1
    }

    func jumpToTop() {
        promptJump = .top
        promptJumpRequest += 1
    }

    func jumpToLatest() {
        promptJump = .latest
        promptJumpRequest += 1
    }

    func presentFind(query: String?) {
        showFind(query: query)
    }

    func showFind(query: String? = nil) {
        let nextQuery = query?.trimmingCharacters(in: .whitespacesAndNewlines)
        let queryChanged = nextQuery.map { !$0.isEmpty && $0 != findState.queryText } ?? false
        if let nextQuery, !nextQuery.isEmpty {
            findState.queryText = nextQuery
        }
        if !findState.isPresented {
            findState.isPresented = true
            updateFindMatches(jumpToNearest: true)
        } else if queryChanged {
            updateFindMatches(jumpToNearest: true)
        }
        findState.findFocusRequest += 1
    }

    func findQueryChanged() { updateFindMatches(jumpToNearest: true) }

    /// Finds matches in every message. Jumping picks the first match at or below the top of the
    /// view, so typing a query doesn't throw the reader to the start of the chat.
    func updateFindMatches(jumpToNearest: Bool) {
        let previous = activeMatchMessage
        let messages = messages()
        var ranges: [NSRange] = []
        var owners: [UUID] = []
        var truncated = false
        do {
            for message in messages where !findState.queryText.isEmpty {
                let result = try DocumentSearch.findMatches(pattern: findState.queryText, in: message.visibleText as NSString,
                                                            options: findState.options)
                ranges += result.ranges
                owners += Array(repeating: message.id, count: result.ranges.count)
                truncated = truncated || result.wasTruncated
            }
        } catch {
            matchMessages = []
            findState.updateResults(matches: [], wasTruncated: false, activeIndex: nil,
                                    error: (error as? SearchError)?.message ?? error.localizedDescription)
            objectWillChange.send()
            return
        }
        matchMessages = owners
        var active: Int?
        if !owners.isEmpty {
            if jumpToNearest {
                let order = Dictionary(messages.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
                let top = topItemID.flatMap { order[$0] } ?? 0
                active = owners.firstIndex { (order[$0] ?? 0) >= top } ?? 0
            } else {
                active = previous.flatMap { message in owners.firstIndex(of: message) }
                    ?? min(findState.activeMatchIndex ?? 0, owners.count - 1)
            }
        }
        findState.updateResults(matches: ranges, wasTruncated: truncated, activeIndex: active, error: nil)
        objectWillChange.send()
        if jumpToNearest, active != nil { findScrollRequest += 1 }
    }

    func findNext() { step(forward: true) }
    func findPrevious() { step(forward: false) }

    private func step(forward: Bool) {
        guard findState.isPresented, !matchMessages.isEmpty else { showFind(); return }
        let count = matchMessages.count
        let current = findState.activeMatchIndex ?? (forward ? -1 : 0)
        findState.activeMatchIndex = ((current + (forward ? 1 : -1)) % count + count) % count
        findScrollRequest += 1
    }

    func closeFind() {
        findState.isPresented = false
        objectWillChange.send()
    }

    func replaceCurrentMatch() {}
    func replaceAllMatches() {}
}

/// The find bar's query and options, for highlighting transcript text.
struct ChatFindHighlight: Equatable {
    let pattern: String
    let options: DocumentSearchOptions

    func ranges(in text: String) -> [NSRange] {
        (try? DocumentSearch.findMatches(pattern: pattern, in: text as NSString, options: options).ranges) ?? []
    }
}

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

private struct ChatFindHighlightKey: EnvironmentKey {
    static let defaultValue: ChatFindHighlight? = nil
}

extension EnvironmentValues {
    /// What the chat's find bar is looking for; transcript text highlights each match.
    /// (Swift package builds can't load the `@Entry` macro plugin.)
    var chatFindHighlight: ChatFindHighlight? {
        get { self[ChatFindHighlightKey.self] }
        set { self[ChatFindHighlightKey.self] = newValue }
    }
}

/// Transcript text with the find bar's query highlighted.
struct ChatFindText: View {
    let text: String
    @Environment(\.chatFindHighlight) private var highlight

    var body: some View {
        if let highlight {
            Text(Self.highlighted(text, highlight.ranges(in: text)))
        } else {
            Text(text)
        }
    }

    static func highlighted(_ text: String, _ ranges: [NSRange]) -> AttributedString {
        var attributed = AttributedString(text)
        let utf16 = text.utf16
        for range in ranges {
            guard let lower = String.Index(utf16.index(utf16.startIndex, offsetBy: range.location), within: text),
                  let upper = String.Index(utf16.index(utf16.startIndex, offsetBy: NSMaxRange(range)), within: text),
                  let start = AttributedString.Index(lower, within: attributed),
                  let end = AttributedString.Index(upper, within: attributed) else { continue }
            attributed[start..<end].backgroundColor = Color(nsColor: .findHighlightColor).opacity(0.55)
        }
        return attributed
    }
}

/// A run of tool calls and edits, collapsed to a count. While it's the newest output of a
/// running turn, the collapsed line also shows the latest call.
struct ChatActivityGroup: View {
    let lines: [ChatMessage]
    let isLive: Bool
    @Binding var isExpanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    Text(ChatTranscript.summary(lines))
                    if !isExpanded, isLive, let last = lines.last {
                        Text("· " + last.text)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(ChatTranscript.summary(lines))
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            .help(isExpanded ? "Hide tool calls" : "Show tool calls")
            if isExpanded {
                ForEach(lines) { line in
                    ChatFindText(text: line.text)
                        .textSelection(.enabled)
                        .padding(.leading, 18)
                        .id(line.id)
                }
            }
        }
        .font(.callout)
        .foregroundStyle(.paneSecondary)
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
        let pendingProposalCount = window.pendingPlanProposals(chatID: session.id).count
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
        let pendingProposals = window.pendingPlanProposals(chatID: session.id)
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
                            title: ChatView.approvalTitle(request),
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
