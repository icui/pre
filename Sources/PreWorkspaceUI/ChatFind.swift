import EditorCore
import SwiftUI

/// Where a chat is scrolled and what it's searching for. Owned by the chat's composer, so it
/// outlives the view: switching to another entry and back keeps the position and the find bar.
/// It drives the editor's find bar (`EditorFindBar`) for Find in Chat, without Replace.
@MainActor
public final class ChatNavigator: ObservableObject, FindBarController {
    /// True while the view is at the bottom, so streaming output keeps it there. Scrolling up
    /// turns it off; reaching the bottom again (or Jump to Latest, or sending) turns it back on.
    @Published public var following = true
    /// Conversation messages when `following` turned off, to tell whether anything new arrived.
    public var seenCount = 0
    /// True while a trackpad or mouse scroll is under way, so streaming output doesn't fight it.
    public var userScrolling = false
    /// The transcript item at the top of the view, for prompt jumps and restoring the position.
    public var topItemID: UUID?
    /// Expanded groups of tool calls, by the group's id.
    @Published public var expandedGroups: Set<UUID> = []

    public enum PromptJump {
        case step(forward: Bool)
        case message(UUID)
        case review(UUID)
        case proposal(String)
        case approval(String)
        case userInput(String)
        case top
        case latest
    }

    @Published public private(set) var promptJumpRequest = 0
    public private(set) var promptJump: PromptJump = .step(forward: false)

    public init() {}

    public let findState = EditorFindState()
    public var supportsReplace: Bool { false }
    /// The message holding each match in `findState.matches`, in transcript order.
    public private(set) var matchMessages: [UUID] = []
    /// What was searched in each message, kept so a streaming reply parses only itself again.
    private var searched: [UUID: (source: String, text: String)] = [:]
    /// Bumped to scroll the current match into view.
    @Published public private(set) var findScrollRequest = 0
    /// The chat's messages, supplied by the view.
    public var messages: () -> [ChatMessage] = { [] }

    /// The message holding the current match.
    public var activeMatchMessage: UUID? {
        findState.activeMatchIndex.flatMap { matchMessages.indices.contains($0) ? matchMessages[$0] : nil }
    }

    /// How far into its message the current match starts, from 0 (start) to 1 (end), so a jump
    /// can land on the match inside a long reply rather than at the reply's top.
    public var activeMatchFraction: Double {
        guard let index = findState.activeMatchIndex, findState.matches.indices.contains(index),
              let id = activeMatchMessage, let text = searched[id]?.text else { return 0 }
        let length = (text as NSString).length
        return length > 0 ? min(1, Double(findState.matches[index].location) / Double(length)) : 0
    }

    /// What the transcript highlights: the query and options while the find bar is open.
    public var highlight: ChatFindHighlight? {
        guard findState.isPresented, !findState.queryText.isEmpty, findState.errorMessage == nil else { return nil }
        return ChatFindHighlight(pattern: findState.queryText, options: findState.options)
    }

    public func jumpToPrompt(forward: Bool) {
        promptJump = .step(forward: forward)
        promptJumpRequest += 1
    }

    public func jumpToPrompt(id: UUID) {
        promptJump = .message(id)
        promptJumpRequest += 1
    }

    public func jumpToReview(id: UUID) {
        promptJump = .review(id)
        promptJumpRequest += 1
    }

    public func jumpToProposal(id: String) {
        promptJump = .proposal(id)
        promptJumpRequest += 1
    }

    public func jumpToApproval(id: String) {
        promptJump = .approval(id)
        promptJumpRequest += 1
    }

    public func jumpToUserInput(id: String) {
        promptJump = .userInput(id)
        promptJumpRequest += 1
    }

    public func jumpToTop() {
        promptJump = .top
        promptJumpRequest += 1
    }

    public func jumpToLatest() {
        promptJump = .latest
        promptJumpRequest += 1
    }

    public func presentFind(query: String?) {
        showFind(query: query)
    }

    public func showFind(query: String? = nil) {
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

    public func findQueryChanged() { updateFindMatches(jumpToNearest: true) }

    /// Finds matches in every message. Jumping picks the first match at or below the top of the
    /// view, so typing a query doesn't throw the reader to the start of the chat.
    public func updateFindMatches(jumpToNearest: Bool) {
        let previous = activeMatchMessage
        // Which of its message's matches the current one is.
        let ordinal = previous.flatMap { message in
            matchMessages.firstIndex(of: message).map { (findState.activeMatchIndex ?? $0) - $0 }
        } ?? 0
        let known = searched
        searched = [:]
        let messages = messages()
        var ranges: [NSRange] = []
        var owners: [UUID] = []
        var truncated = false
        do {
            for message in messages where !findState.queryText.isEmpty {
                let text = Self.searchText(message, known: known[message.id])
                searched[message.id] = (message.visibleText, text)
                let result = try DocumentSearch.findMatches(pattern: findState.queryText, in: text as NSString,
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
                active = previous.flatMap { message in owners.indices.filter { owners[$0] == message }.prefix(ordinal + 1).last }
                    ?? min(findState.activeMatchIndex ?? 0, owners.count - 1)
            }
        }
        findState.updateResults(matches: ranges, wasTruncated: truncated, activeIndex: active, error: nil)
        objectWillChange.send()
        if jumpToNearest, active != nil { findScrollRequest += 1 }
    }

    /// The message as the transcript shows it: a reply's text without its Markdown.
    private static func searchText(_ message: ChatMessage, known: (source: String, text: String)?) -> String {
        let source = message.visibleText
        guard message.role == .assistant else { return source }
        if let known, known.source == source { return known.text }
        return ChatSegment.shownText(source)
    }

    public func findNext() { step(forward: true) }
    public func findPrevious() { step(forward: false) }

    private func step(forward: Bool) {
        guard findState.isPresented, !matchMessages.isEmpty else { showFind(); return }
        let count = matchMessages.count
        let current = findState.activeMatchIndex ?? (forward ? -1 : 0)
        findState.activeMatchIndex = ((current + (forward ? 1 : -1)) % count + count) % count
        findScrollRequest += 1
    }

    public func closeFind() {
        findState.isPresented = false
        objectWillChange.send()
    }

    public func replaceCurrentMatch() {}
    public func replaceAllMatches() {}
}

/// The find bar's query and options, for highlighting transcript text.
public struct ChatFindHighlight: Equatable, Sendable {
    public let pattern: String
    public let options: DocumentSearchOptions

    public func ranges(in text: String) -> [NSRange] {
        (try? DocumentSearch.findMatches(pattern: pattern, in: text as NSString, options: options).ranges) ?? []
    }
}

private struct ChatFindHighlightKey: EnvironmentKey {
    public static let defaultValue: ChatFindHighlight? = nil
}

extension EnvironmentValues {
    /// What the chat's find bar is looking for; transcript text highlights each match.
    /// (Swift package builds can't load the `@Entry` macro plugin.)
    public var chatFindHighlight: ChatFindHighlight? {
        get { self[ChatFindHighlightKey.self] }
        set { self[ChatFindHighlightKey.self] = newValue }
    }
}

/// Transcript text with the find bar's query highlighted.
public struct ChatFindText: View {
    let text: String
    @Environment(\.chatFindHighlight) private var highlight

    public init(text: String) { self.text = text }

    public var body: some View {
        if let highlight {
            Text(Self.highlighted(text, highlight.ranges(in: text)))
        } else {
            Text(text)
        }
    }

    nonisolated static func highlighted(_ text: String, _ ranges: [NSRange]) -> AttributedString {
        highlighted(AttributedString(text), text, ranges)
    }

    nonisolated static func highlighted(_ original: AttributedString, _ text: String, _ ranges: [NSRange]) -> AttributedString {
        var attributed = original
        let utf16 = text.utf16
        for range in ranges {
            guard let lower = String.Index(utf16.index(utf16.startIndex, offsetBy: range.location), within: text),
                  let upper = String.Index(utf16.index(utf16.startIndex, offsetBy: NSMaxRange(range)), within: text),
                  let start = AttributedString.Index(lower, within: attributed),
                  let end = AttributedString.Index(upper, within: attributed) else { continue }
            attributed[start..<end].backgroundColor = Color.findHighlight.opacity(0.55)
        }
        return attributed
    }
}

extension ChatFindHighlight {
    /// Styled text, such as a table's cells, with each match marked.
    public func marking(_ text: AttributedString) -> AttributedString {
        let plain = String(text.characters)
        return ChatFindText.highlighted(text, plain, ranges(in: plain))
    }
}
