import AppKit
import EditorCore
import PreWorkspaceUI
import SwiftUI

/// Per-buffer state for the in-page Find & Replace bar (`⌘F` / `⌥⌘F`), owned by `FileBuffer`
/// so queries, options and match highlights persist when switching views or popping out.
@MainActor
final class EditorFindState: ObservableObject {
    @Published var isPresented: Bool = false
    @Published var showReplace: Bool = false
    @Published var queryText: String = ""
    @Published var replacementText: String = ""
    @Published var isCaseSensitive: Bool = false
    @Published var isWholeWord: Bool = false
    @Published var isRegex: Bool = false

    @Published private(set) var matches: [NSRange] = []
    @Published private(set) var matchCount: Int = 0
    @Published private(set) var wasTruncated: Bool = false
    @Published var activeMatchIndex: Int? = nil
    @Published private(set) var errorMessage: String? = nil

    @Published var findFocusRequest: Int = 0
    @Published var replaceFocusRequest: Int = 0

    /// Caret offset captured when Find opens or steps, so incremental typing stays anchored.
    var searchAnchor: Int = 0
    weak var findField: NSTextField?
    weak var replaceField: NSTextField?

    var options: DocumentSearchOptions {
        DocumentSearchOptions(
            isCaseSensitive: isCaseSensitive,
            isWholeWord: isWholeWord,
            isRegex: isRegex
        )
    }

    var matchStatusText: String? {
        guard !queryText.isEmpty, errorMessage == nil else { return nil }
        guard matchCount > 0 else { return "No matches" }
        let suffix = wasTruncated ? "+" : ""
        if let index = activeMatchIndex, index >= 0, index < matchCount {
            return "\(index + 1) of \(matchCount)\(suffix)"
        }
        return "\(matchCount)\(suffix)"
    }

    func updateResults(matches: [NSRange], wasTruncated: Bool, activeIndex: Int?, error: String?) {
        self.matches = matches
        self.matchCount = matches.count
        self.wasTruncated = wasTruncated
        self.activeMatchIndex = activeIndex
        self.errorMessage = error
    }

    func updateMatchCount(_ count: Int, wasTruncated: Bool, activeIndex: Int?, error: String?) {
        self.matches = []
        self.matchCount = count
        self.wasTruncated = wasTruncated
        self.activeMatchIndex = activeIndex
        self.errorMessage = error
    }

    /// True when `responder` is this bar's Find or Replace text field (or its active field editor).
    func ownsFirstResponder(_ responder: NSResponder?) -> Bool {
        guard let responder else { return false }
        if responder === findField || responder === replaceField { return true }
        if let editor = responder as? NSTextView, editor.isFieldEditor {
            return editor.delegate === findField || editor.delegate === replaceField
        }
        return false
    }

    func isFindFieldFocused(_ responder: NSResponder?) -> Bool {
        guard let responder, let findField else { return false }
        if responder === findField { return true }
        if let editor = responder as? NSTextView, editor.isFieldEditor {
            return editor.delegate === findField
        }
        return false
    }
}

/// Shared macOS `.find` pasteboard sync across all in-page Find bars.
enum FindPasteboard {
    static func read() -> String? {
        NSPasteboard(name: .find).string(forType: .string)
    }

    static func write(_ string: String) {
        guard !string.isEmpty else { return }
        let pasteboard = NSPasteboard(name: .find)
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }
}

/// What the in-page find bar drives: a file buffer (Find & Replace) or any searchable pane (Find only).
@MainActor
protocol FindBarController: AnyObject {
    var findState: EditorFindState { get }
    /// False hides the Replace toggle and row.
    var supportsReplace: Bool { get }
    /// True when the pane has a text selection that can seed `⌘E` (Use Selection for Find).
    var supportsUseSelectionForFind: Bool { get }
    /// Optional pane title shown in the unified input box's Find in Page match.
    var findDisplayName: String? { get }
    func presentFind(query: String?)
    func findQueryChanged()
    func updateFindMatches(jumpToNearest: Bool)
    func findNext()
    func findPrevious()
    func closeFind()
    func useSelectionForFind()
    func replaceCurrentMatch()
    func replaceAllMatches()
    func countMatchesForUnifiedInput(pattern: String) -> DocumentMatchCount?
}

extension FindBarController {
    var supportsReplace: Bool { false }
    var supportsUseSelectionForFind: Bool { false }
    var findDisplayName: String? { nil }
    func useSelectionForFind() {}
    func replaceCurrentMatch() {}
    func replaceAllMatches() {}
    func countMatchesForUnifiedInput(pattern: String) -> DocumentMatchCount? { nil }
}

extension FileBuffer: FindBarController {
    var supportsReplace: Bool { true }
    var supportsUseSelectionForFind: Bool { true }
    var findDisplayName: String? { displayName }
    func presentFind(query: String?) { presentFindBar(showReplace: false, query: query) }
    func closeFind() { closeFindBar() }
    func countMatchesForUnifiedInput(pattern: String) -> DocumentMatchCount? {
        try? DocumentSearch.countMatches(
            pattern: pattern,
            in: storage.mutableString,
            options: findState.options,
            maxMatches: 1_000
        )
    }
}

/// Modern in-page Find & Replace bar placed above `TextEditorView` inside `FileEditor` (and
/// above a chat's transcript, without Replace), matching `FindInFilesView`'s controls and
/// spanning the full pane width (including the gutter).
struct EditorFindBar: View {
    let buffer: any FindBarController
    @ObservedObject var state: EditorFindState
    var title = "Find in Page"
    @Environment(\.isOccludedByPopup) private var isOccluded

    var body: some View {
        VStack(spacing: 0) {
            findRow
            if state.showReplace, buffer.supportsReplace {
                Divider()
                replaceRow
            }
            if let errorMessage = state.errorMessage {
                Divider()
                errorBanner(errorMessage)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityIdentifier("PreEditorFindBar")
        .onExitCommand { buffer.closeFind() }
        .onChange(of: state.isCaseSensitive) { buffer.updateFindMatches(jumpToNearest: true) }
        .onChange(of: state.isWholeWord) { buffer.updateFindMatches(jumpToNearest: true) }
        .onChange(of: state.isRegex) { buffer.updateFindMatches(jumpToNearest: true) }
    }

    private var findRow: some View {
        HStack(spacing: 6) {
            if buffer.supportsReplace {
                FindBarIconButton(
                    symbol: state.showReplace ? "chevron.down" : "chevron.right",
                    symbolSize: 10,
                    symbolWeight: .semibold,
                    size: CGSize(width: 20, height: 22),
                    help: state.showReplace ? "Hide Replace" : "Show Replace (⌥⌘F)",
                    accessibilityLabel: state.showReplace ? "Hide Replace" : "Show Replace",
                    accessibilityID: "PreEditorFindReplaceToggle"
                ) {
                    state.showReplace.toggle()
                    if state.showReplace && !state.queryText.isEmpty {
                        state.replaceFocusRequest += 1
                    }
                }
                .fixedSize()
            }

            Image(systemName: "magnifyingglass")
                .font(.system(size: 13))
                .foregroundStyle(.paneSecondary)
                .frame(width: 14)

            FindSearchField(
                text: $state.queryText,
                placeholder: "Find…",
                focusRequest: state.findFocusRequest,
                canAutoFocus: !isOccluded,
                accessibilityID: "PreEditorFindQueryField",
                onTextChanged: { buffer.findQueryChanged() },
                onSubmit: { buffer.findNext() },
                onShiftSubmit: { buffer.findPrevious() },
                onEscape: { buffer.closeFind() },
                onTab: state.showReplace && buffer.supportsReplace ? { state.replaceFocusRequest += 1 } : nil,
                onRegisterField: { state.findField = $0 }
            )
            .frame(minWidth: 60, maxWidth: .infinity, minHeight: 22, maxHeight: 22)

            if !state.queryText.isEmpty {
                Button {
                    state.queryText = ""
                    buffer.findQueryChanged()
                    state.findFocusRequest += 1
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.paneTertiary)
                }
                .buttonStyle(.plain)
                .help("Clear Find")
                .accessibilityLabel("Clear Find")
            }

            if let status = state.matchStatusText {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(state.matchCount == 0 ? .tertiary : .secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 2)
                    .accessibilityIdentifier("PreEditorFindStatusLabel")
            }

            HStack(spacing: 2) {
                FindOptionButton(
                    label: "Aa",
                    help: "Match Case",
                    isOn: $state.isCaseSensitive,
                    accessibilityID: "PreEditorFindCaseToggle"
                )
                FindOptionButton(
                    label: "ab",
                    help: "Match Whole Word",
                    isOn: $state.isWholeWord,
                    underlined: true,
                    accessibilityID: "PreEditorFindWholeWordToggle"
                )
                FindOptionButton(
                    label: ".*",
                    help: "Use Regular Expression",
                    isOn: $state.isRegex,
                    accessibilityID: "PreEditorFindRegexToggle"
                )
            }
            .fixedSize()

            HStack(spacing: 2) {
                FindBarIconButton(
                    symbol: "chevron.up",
                    symbolSize: 11,
                    symbolWeight: .medium,
                    help: "Previous Match (⇧⌘G)",
                    accessibilityLabel: "Previous Match",
                    accessibilityID: "PreEditorFindPreviousButton",
                    isDisabled: state.matchCount == 0
                ) {
                    buffer.findPrevious()
                }
                FindBarIconButton(
                    symbol: "chevron.down",
                    symbolSize: 11,
                    symbolWeight: .medium,
                    help: "Next Match (⌘G)",
                    accessibilityLabel: "Next Match",
                    accessibilityID: "PreEditorFindNextButton",
                    isDisabled: state.matchCount == 0
                ) {
                    buffer.findNext()
                }
            }
            .fixedSize()

            FindBarIconButton(
                symbol: "xmark",
                symbolSize: 11,
                symbolWeight: .medium,
                size: CGSize(width: 24, height: 24),
                help: "Close Find (Esc)",
                accessibilityLabel: "Close Find",
                accessibilityID: "PreEditorFindCloseButton"
            ) {
                buffer.closeFind()
            }
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var replaceRow: some View {
        HStack(spacing: 6) {
            Color.clear.frame(width: 20, height: 1)

            Image(systemName: "arrow.turn.down.right")
                .font(.system(size: 12))
                .foregroundStyle(.paneSecondary)
                .frame(width: 14)

            HStack(spacing: 4) {
                FindSearchField(
                    text: $state.replacementText,
                    placeholder: "Replace…",
                    focusRequest: state.replaceFocusRequest,
                    canAutoFocus: !isOccluded,
                    accessibilityID: "PreEditorReplaceField",
                    onTextChanged: {},
                    onSubmit: { buffer.replaceCurrentMatch() },
                    onEscape: { buffer.closeFind() },
                    onBacktab: { state.findFocusRequest += 1 },
                    onRegisterField: { state.replaceField = $0 }
                )
                .frame(minWidth: 60, maxWidth: .infinity, minHeight: 20, maxHeight: 20)

                if !state.replacementText.isEmpty {
                    Button {
                        state.replacementText = ""
                        state.replaceFocusRequest += 1
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.paneTertiary)
                    }
                    .buttonStyle(.plain)
                    .help("Clear Replacement")
                    .accessibilityLabel("Clear Replacement")
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.fill.quaternary))

            let replaceDisabled = state.matchCount == 0 || state.queryText.isEmpty || state.errorMessage != nil
            FindBarTextButton(
                title: "Replace",
                help: "Replace Current Match",
                accessibilityID: "PreEditorReplaceButton",
                isDisabled: replaceDisabled
            ) {
                buffer.replaceCurrentMatch()
            }
            .fixedSize()

            FindBarTextButton(
                title: "All",
                help: "Replace All Matches",
                accessibilityID: "PreEditorReplaceAllButton",
                isDisabled: replaceDisabled
            ) {
                buffer.replaceAllMatches()
            }
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.background.secondary)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .foregroundStyle(.paneSecondary)
                .lineLimit(2)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.background.secondary)
        .accessibilityIdentifier("PreEditorFindErrorBanner")
    }
}

private struct FindBarIconButton: View {
    let symbol: String
    var symbolSize: CGFloat = 12
    var symbolWeight: Font.Weight = .regular
    var size: CGSize = CGSize(width: 24, height: 24)
    let help: String
    let accessibilityLabel: String
    let accessibilityID: String
    var isDisabled: Bool = false
    let action: () -> Void
    @StateObject private var hover = HoverState()

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: symbolSize, weight: symbolWeight))
                .foregroundStyle(isDisabled ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.paneSecondary))
                .frame(width: size.width, height: size.height)
                .background {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(!isDisabled && hover.isHovering ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear))
                }
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { hover.isHovering = $0 }
        .help(help)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier(accessibilityID)
    }
}

private struct FindBarTextButton: View {
    let title: String
    let help: String
    let accessibilityID: String
    let isDisabled: Bool
    let action: () -> Void
    @StateObject private var hover = HoverState()

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(isDisabled ? .tertiary : .primary)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(!isDisabled && hover.isHovering ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.fill.quaternary))
                }
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { hover.isHovering = $0 }
        .help(help)
        .accessibilityIdentifier(accessibilityID)
    }
}
