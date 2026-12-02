import AppKit
import EditorCore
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
        guard !matches.isEmpty else { return "No matches" }
        let suffix = wasTruncated ? "+" : ""
        if let index = activeMatchIndex, matches.indices.contains(index) {
            return "\(index + 1) of \(matches.count)\(suffix)"
        }
        return "\(matches.count)\(suffix)"
    }

    func updateResults(matches: [NSRange], wasTruncated: Bool, activeIndex: Int?, error: String?) {
        self.matches = matches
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

/// What the in-page find bar drives: a file buffer (Find & Replace) or a chat (Find only).
@MainActor
protocol FindBarController: AnyObject {
    var findState: EditorFindState { get }
    /// False hides the Replace toggle and row.
    var supportsReplace: Bool { get }
    func findQueryChanged()
    func updateFindMatches(jumpToNearest: Bool)
    func findNext()
    func findPrevious()
    func closeFind()
    func replaceCurrentMatch()
    func replaceAllMatches()
}

extension FileBuffer: FindBarController {
    var supportsReplace: Bool { true }
    func closeFind() { closeFindBar() }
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
                    .foregroundStyle(state.matches.isEmpty ? .tertiary : .secondary)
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
            .padding(2)
            .background(Capsule().fill(.fill.quaternary))
            .fixedSize()

            HStack(spacing: 2) {
                FindBarCapsuleButton(
                    symbol: "chevron.up",
                    help: "Previous Match (⇧⌘G)",
                    accessibilityLabel: "Previous Match",
                    accessibilityID: "PreEditorFindPreviousButton",
                    isDisabled: state.matches.isEmpty
                ) {
                    buffer.findPrevious()
                }
                FindBarCapsuleButton(
                    symbol: "chevron.down",
                    help: "Next Match (⌘G)",
                    accessibilityLabel: "Next Match",
                    accessibilityID: "PreEditorFindNextButton",
                    isDisabled: state.matches.isEmpty
                ) {
                    buffer.findNext()
                }
            }
            .padding(2)
            .background(Capsule().fill(.fill.quaternary))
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

            let replaceDisabled = state.matches.isEmpty || state.queryText.isEmpty || state.errorMessage != nil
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
    let action: () -> Void
    @StateObject private var hover = HoverState()

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: symbolSize, weight: symbolWeight))
                .foregroundStyle(.paneSecondary)
                .frame(width: size.width, height: size.height)
                .background {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hover.isHovering ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear))
                }
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovering = $0 }
        .help(help)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier(accessibilityID)
    }
}

private struct FindBarCapsuleButton: View {
    let symbol: String
    let help: String
    let accessibilityLabel: String
    let accessibilityID: String
    let isDisabled: Bool
    let action: () -> Void
    @StateObject private var hover = HoverState()

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isDisabled ? .quaternary : .secondary)
                .frame(width: 22, height: 20)
                .background {
                    Capsule().fill(
                        !isDisabled && hover.isHovering ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear)
                    )
                }
                .contentShape(Capsule())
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
