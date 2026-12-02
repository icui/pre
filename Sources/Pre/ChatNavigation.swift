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
    /// The transcript item at the top of the view, for prompt jumps and restoring the position.
    var topItemID: UUID?
    /// Expanded groups of tool calls, by the group's id.
    @Published var expandedGroups: Set<UUID> = []

    enum PromptJump {
        case step(forward: Bool)
        case message(UUID)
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

    func showFind() {
        if !findState.isPresented {
            findState.isPresented = true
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
                let result = try DocumentSearch.findMatches(pattern: findState.queryText, in: message.text as NSString,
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
    /// The navigator of the chat in the focused pane or popup, for Find and the prompt commands.
    var activeChatNavigator: ChatNavigator? {
        guard let id = area.activeEntry, entry(id: id)?.kind == .chat, chats.session(id) != nil else { return nil }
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

/// Header toolbar menu listing every user prompt in a chat; picking one scrolls that prompt to the top.
struct ChatPromptMenu: View {
    @ObservedObject var window: WorkspaceWindowModel
    let session: ChatSession

    var body: some View {
        let prompts = ChatTranscript.prompts(in: session.messages)
        Menu {
            ForEach(prompts) { prompt in
                Button(prompt.title) {
                    window.chatComposer(for: session.id).navigator.jumpToPrompt(id: prompt.id)
                }
            }
        } label: {
            Image(systemName: "list.bullet")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(FlatToolbarButtonStyle())
        .disabled(prompts.isEmpty)
        .fixedSize()
        .accessibilityLabel("Prompts")
        .accessibilityIdentifier("PreChatPromptsButton")
        .help(prompts.isEmpty ? "Prompts" : "Jump to Prompt (\(prompts.count))")
    }
}
