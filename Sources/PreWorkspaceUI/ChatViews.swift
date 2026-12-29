import EditorCore
import SwiftUI

/// Keep the destination visible while typing when Run On points elsewhere.
public struct ChatDestinationIndicator: View {
    private let place: ChatPlace
    private let runOn: RunDestinationPreference?
    @State private var showingDetails = false

    public init(place: ChatPlace, runOn: RunDestinationPreference?) {
        self.place = place
        self.runOn = runOn
    }

    public var body: some View {
        if runOn == nil || place.host.hostID != runOn?.host.hostID || place.worktree?.id != runOn?.worktree?.id {
            Button { showingDetails.toggle() } label: {
                Label(place.title, systemImage: place.worktree != nil ? "arrow.triangle.branch" :
                        (place.host == .thisMac ? "desktopcomputer" : "server.rack"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Chat destination, \(place.title)")
            .help("Show where this chat and new chats run")
            .popover(isPresented: $showingDetails) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("This chat stays on \(place.title).")
                    if let runOn {
                        Text("New chats run on \(runOn.title).")
                    } else {
                        Text("Choose a host in Run On for new chats.")
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(idealWidth: 260, maxWidth: 300, alignment: .leading)
                .padding()
                .presentationCompactAdaptation(.popover)
            }
        }
    }
}

@MainActor @ViewBuilder
public func chatTranscript<Plain: View, Reply: View, Images: View, Attachments: View, After: View>(
    _ session: ChatSession, expanded: Binding<Set<UUID>>,
    @ViewBuilder plain: @escaping (String) -> Plain,
    @ViewBuilder reply: @escaping (String) -> Reply,
    @ViewBuilder images: @escaping (ChatMessage) -> Images,
    @ViewBuilder attachments: @escaping (ChatMessage) -> Attachments,
    @ViewBuilder after: @escaping (ChatTranscriptItem) -> After
) -> some View {
    let items = ChatTranscript.items(session.messages)
    ForEach(items) { item in
        switch item {
        case .message(let message):
            ChatMessageView(message: message, plain: plain, reply: reply,
                            images: { images(message) }, attachments: { attachments(message) }).id(message.id)
        case .activity(let lines):
            ChatActivityGroup(plain: plain, lines: lines, isLive: session.isRunning && item.id == items.last?.id, isExpanded: Binding(
                get: { expanded.wrappedValue.contains(item.id) },
                set: { if $0 { expanded.wrappedValue.insert(item.id) } else { expanded.wrappedValue.remove(item.id) } }
            )).id(item.id)
        }
        after(item)
    }
}

@MainActor @ViewBuilder
public func chatQueue(_ session: ChatSession, sendNow: @escaping () -> Void, cancel: @escaping () -> Void) -> some View {
    if let wait = session.writeWait {
        HStack(spacing: 8) {
            Label(wait.reason, systemImage: "hourglass")
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Send Now") { sendNow() }
                .help("Start this run now, while “\(wait.holderTitle)” is still editing")
            Button("Cancel") { cancel() }
                .help("Stop waiting and put the message back in the composer")
        }
        .padding(10)
        .chatCardSurface()
        let held = "“\(ChatSession.title(for: session.queue.first?.visibleText ?? "", limit: 60))”"
        Text(session.queue.count == 1 ? "\(held) sends when it finishes."
                                      : "\(held) and \(session.queue.count - 1) more send when it finishes.")
            .font(.callout)
            .foregroundStyle(.paneSecondary)
    } else if !session.queue.isEmpty {
        Label(session.queue.count == 1 ? "1 follow-up queued" : "\(session.queue.count) follow-ups queued",
              systemImage: "text.badge.plus")
            .font(.callout)
            .foregroundStyle(.paneSecondary)
    }
}

@MainActor @ViewBuilder
public func chatPrompts(_ session: ChatSession, approve: @escaping (AgentApprovalRequest, AgentApprovalDecision) -> Void,
                    respond: @escaping (AgentUserInputRequest, AgentUserInputResponse) -> Void) -> some View {
    ForEach(session.run.pendingApprovals, id: \.id) { request in
        ChatApprovalCard(request: request, approve: approve)
            .id("approval:\(request.id)")
    }
    ForEach(session.run.pendingUserInputs) { request in
        UserInputCard(request: request) { response in
            respond(request, response)
        }
        .id("userInput:\(request.id)")
    }
}

public struct ChatApprovalCard: View {
    let request: AgentApprovalRequest
    let approve: (AgentApprovalRequest, AgentApprovalDecision) -> Void
    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(Self.approvalTitle(request), systemImage: "hand.raised")
                .font(.callout.weight(.semibold))
            Text(request.summary)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(6)
            if let detail = request.detail, !detail.isEmpty {
                Text(detail).font(.caption).foregroundStyle(.paneSecondary)
            }
            HStack {
                Spacer()
                Button("Deny") { approve(request, .deny) }
                Button("Allow for Session") { approve(request, .approveForSession) }
                    .help(Self.sessionGrantHelp(request))
                Button("Allow") { approve(request, .approveOnce) }
            }
        }
        .padding(10)
        .chatCardSurface()
    }

    public static func sessionGrantHelp(_ request: AgentApprovalRequest) -> String {
        if request.kind == .command {
            return "Allow this, and every command in this chat until you change permissions or Pre quits."
        }
        if request.allowsSessionGrant { return "Allow this and let the agent's session skip asking again." }
        return "Allow this, and every \(request.toolName) request in this chat until you change permissions or Pre quits."
    }

    public static func approvalTitle(_ request: AgentApprovalRequest) -> String {
        switch request.kind {
        case .command: "Run this command?"
        case .fileEdit: "Edit this file?"
        case .tool: "Use \(request.toolName)?"
        }
    }

}

private struct UserInputCard: View {
    final class DraftState: ObservableObject {
        @Published var selectedByQuestion: [String: Set<String>] = [:]
        @Published var otherTextByQuestion: [String: String] = [:]
    }

    let request: AgentUserInputRequest
    let onRespond: (AgentUserInputResponse) -> Void

    @StateObject private var state = DraftState()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(request.title ?? "Agent has a question", systemImage: "questionmark.bubble")
                .font(.callout.weight(.semibold))

            ForEach(Array(request.questions.enumerated()), id: \.element.id) { index, question in
                if index > 0 {
                    Divider()
                }
                questionView(question)
            }

            HStack {
                Spacer()
                Button("Cancel") { onRespond(.cancelled) }
                Button("Submit") { submit() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSubmit)
            }
        }
        .padding(12)
        .chatCardSurface()
    }

    @ViewBuilder
    private func questionView(_ question: AgentUserInputQuestion) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let header = question.header, !header.isEmpty {
                Text(header)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.paneSecondary)
            }
            Text(question.question)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)

            if !question.options.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(question.options, id: \.value) { option in
                        optionRow(option, for: question)
                    }
                }
            }

            if question.allowsOther || question.options.isEmpty {
                let binding = Binding<String>(
                    get: { state.otherTextByQuestion[question.id] ?? "" },
                    set: { newValue in
                        state.otherTextByQuestion[question.id] = newValue
                        if !question.allowsMultiple, !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            state.selectedByQuestion[question.id] = []
                        }
                    }
                )
                let placeholder = question.options.isEmpty ? "Type your answer…" : "Other (optional)…"
                if question.isSecret {
                    SecureField(placeholder, text: binding)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { if canSubmit { submit() } }
                } else {
                    TextField(placeholder, text: binding)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { if canSubmit { submit() } }
                }
            }
        }
    }

    private func optionRow(_ option: AgentUserInputOption, for question: AgentUserInputQuestion) -> some View {
        let isSelected = state.selectedByQuestion[question.id]?.contains(option.value) == true
        let iconName = question.allowsMultiple
            ? (isSelected ? "checkmark.square.fill" : "square")
            : (isSelected ? "checkmark.circle.fill" : "circle")
        return Button {
            var current = state.selectedByQuestion[question.id] ?? []
            if question.allowsMultiple {
                if current.contains(option.value) {
                    current.remove(option.value)
                } else {
                    current.insert(option.value)
                }
                state.selectedByQuestion[question.id] = current
            } else {
                state.selectedByQuestion[question.id] = [option.value]
                state.otherTextByQuestion[question.id] = ""
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: iconName)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(option.label)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    if let description = option.description, !description.isEmpty {
                        Text(description)
                            .font(.caption)
                            .foregroundStyle(.paneSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func answers(for question: AgentUserInputQuestion) -> [String] {
        let chosenSet = state.selectedByQuestion[question.id] ?? []
        var values = question.options.map(\.value).filter { chosenSet.contains($0) }
        let other = (state.otherTextByQuestion[question.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !other.isEmpty, !values.contains(other) {
            values.append(other)
        }
        return values
    }

    private var canSubmit: Bool {
        let requiredSatisfied = request.questions
            .filter(\.isRequired)
            .allSatisfy { !answers(for: $0).isEmpty }
        guard requiredSatisfied else { return false }
        return request.questions.contains { !answers(for: $0).isEmpty }
    }

    private func submit() {
        var collected: [String: [String]] = [:]
        for question in request.questions {
            let values = answers(for: question)
            if !values.isEmpty {
                collected[question.id] = values
            }
        }
        onRespond(.submitted(collected))
    }
}

public struct ChatComposerLayout: Layout {
    public init(geometry: ChatComposerGeometry) { self.geometry = geometry }
    var geometry = ChatComposerGeometry()

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 4 else { return .zero }
        let addSize = subviews[0].sizeThatFits(.unspecified)
        let pickersIdeal = subviews[2].sizeThatFits(.unspecified)
        let sendSize = subviews[3].sizeThatFits(.unspecified)
        let width: CGFloat
        if let proposedWidth = proposal.width, proposedWidth.isFinite {
            width = proposedWidth
        } else {
            let fieldIdeal = subviews[1].sizeThatFits(.unspecified)
            width = addSize.width + fieldIdeal.width + pickersIdeal.width + sendSize.width + geometry.spacing * 3
        }
        return compute(width: width, subviews: subviews, addSize: addSize, pickersIdeal: pickersIdeal, sendSize: sendSize).totalSize
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 4 else { return }
        let addSize = subviews[0].sizeThatFits(.unspecified)
        let pickersIdeal = subviews[2].sizeThatFits(.unspecified)
        let sendSize = subviews[3].sizeThatFits(.unspecified)
        let layout = compute(width: bounds.width, subviews: subviews, addSize: addSize, pickersIdeal: pickersIdeal, sendSize: sendSize)

        let frames = [layout.addFrame, layout.fieldFrame, layout.pickersFrame, layout.sendFrame]
        for (subview, frame) in zip(subviews, frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: frame.width, height: frame.height)
            )
        }
    }

    private func compute(
        width: CGFloat,
        subviews: Subviews,
        addSize: CGSize,
        pickersIdeal: CGSize,
        sendSize: CGSize
    ) -> ChatComposerGeometry.Layout {
        geometry.layout(
            containerWidth: width,
            addSize: addSize,
            pickersIdealSize: pickersIdeal,
            sendSize: sendSize,
            measureField: { subviews[1].sizeThatFits(ProposedViewSize(width: $0, height: nil)) },
            measurePickers: { subviews[2].sizeThatFits(ProposedViewSize(width: $0, height: nil)) }
        )
    }
}


public extension View {
    func chatCardSurface(cornerRadius: CGFloat = 8) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return background(shape.fill(.fill.quaternary))
            .overlay(shape.strokeBorder(.separator.opacity(0.7), lineWidth: 0.5))
    }
}

/// A run of tool calls and edits, collapsed to a count. While it's the newest output of a
/// running turn, the collapsed line also shows the latest call.
private struct ChatActivityGroup<Plain: View>: View {
    let plain: (String) -> Plain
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
            .help(isExpanded ? "Hide activity" : "Show activity")
            if isExpanded {
                ForEach(lines) { line in
                    plain(line.text)
                        .popupSafeTextSelection()
                        .padding(.leading, 18)
                        .id(line.id)
                }
            }
        }
        .font(.callout)
        .foregroundStyle(.paneSecondary)
    }
}

private struct ChatMessageView<Plain: View, Reply: View, Images: View, Attachments: View>: View {
    let message: ChatMessage
    let plain: (String) -> Plain
    let reply: (String) -> Reply
    let images: () -> Images
    let attachments: () -> Attachments
    @StateObject private var state = MessageViewState()

    private final class MessageViewState: ObservableObject {
        @Published var showOriginalPrompt = false
    }

    var body: some View {
        switch message.role {
        case .user:
            VStack(alignment: .trailing, spacing: 6) {
                images()
                if let displayText = message.displayText, !displayText.isEmpty {
                    plain(displayText)
                        .font(.callout)
                        .foregroundStyle(.paneSecondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.06)))
                        .contentShape(RoundedRectangle(cornerRadius: 12))
                        .contextMenu {
                            Button("Show Original Prompt") { state.showOriginalPrompt = true }
                        }
                        .popover(isPresented: $state.showOriginalPrompt, arrowEdge: .bottom) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Original Prompt")
                                    .font(.callout.weight(.medium))
                                ScrollView {
                                    Text(message.text)
                                        .font(.callout)
                                        .popupSafeTextSelection()
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .frame(maxHeight: 220)
                            }
                            .padding(12)
                            .frame(width: 360)
                        }
                } else if !message.text.isEmpty {
                    plain(message.text)
                        .popupSafeTextSelection()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.15)))
                }
                attachments()
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        case .assistant:
            let visible = VoiceReplyExtraction.extract(from: message.text).visible
            reply(visible)
            .frame(maxWidth: .infinity, alignment: .leading)
        case .notice, .activity, .approval:
            plain(message.text)
                .font(.callout)
                .foregroundStyle(.paneSecondary)
                .popupSafeTextSelection()
        }
    }
}

