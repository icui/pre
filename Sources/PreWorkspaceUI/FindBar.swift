import EditorCore
import SwiftUI
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// Per-buffer state for the in-page Find & Replace bar (`⌘F` / `⌥⌘F`), owned by `FileBuffer`
/// so queries, options and match highlights persist when switching views or popping out.
@MainActor
public final class EditorFindState: ObservableObject {
    @Published public var isPresented: Bool = false
    @Published public var showReplace: Bool = false
    @Published public var queryText: String = ""
    @Published public var replacementText: String = ""
    @Published public var isCaseSensitive: Bool = false
    @Published public var isWholeWord: Bool = false
    @Published public var isRegex: Bool = false

    @Published public private(set) var matches: [NSRange] = []
    @Published public private(set) var matchCount: Int = 0
    @Published public private(set) var wasTruncated: Bool = false
    @Published public var activeMatchIndex: Int? = nil
    @Published public private(set) var errorMessage: String? = nil

    @Published public var findFocusRequest: Int = 0 { didSet { focusesReplace = false } }
    @Published public var replaceFocusRequest: Int = 0 { didSet { focusesReplace = true } }
    /// Which field was asked for last, so a bar that is shown again focuses only that one.
    private(set) var focusesReplace = false

    /// Caret offset captured when Find opens or steps, so incremental typing stays anchored.
    public var searchAnchor: Int = 0
    public weak var findField: FindFieldView?
    public weak var replaceField: FindFieldView?

    public init() {}

    public var options: DocumentSearchOptions {
        DocumentSearchOptions(
            isCaseSensitive: isCaseSensitive,
            isWholeWord: isWholeWord,
            isRegex: isRegex
        )
    }

    public var matchStatusText: String? {
        guard !queryText.isEmpty, errorMessage == nil else { return nil }
        guard matchCount > 0 else { return "No matches" }
        let suffix = wasTruncated ? "+" : ""
        if let index = activeMatchIndex, index >= 0, index < matchCount {
            return "\(index + 1) of \(matchCount)\(suffix)"
        }
        return "\(matchCount)\(suffix)"
    }

    public func updateResults(matches: [NSRange], wasTruncated: Bool, activeIndex: Int?, error: String?) {
        self.matches = matches
        self.matchCount = matches.count
        self.wasTruncated = wasTruncated
        self.activeMatchIndex = activeIndex
        self.errorMessage = error
    }

    public func updateMatchCount(_ count: Int, wasTruncated: Bool, activeIndex: Int?, error: String?) {
        self.matches = []
        self.matchCount = count
        self.wasTruncated = wasTruncated
        self.activeMatchIndex = activeIndex
        self.errorMessage = error
    }

    /// Whether the Find field has the keyboard.
    public var isFindFieldFocused: Bool {
        #if canImport(AppKit)
        isFindFieldFocused(findField?.window?.firstResponder)
        #else
        findField?.isFirstResponder == true
        #endif
    }

    #if canImport(AppKit)
    /// True when `responder` is this bar's Find or Replace text field (or its active field editor).
    public func ownsFirstResponder(_ responder: NSResponder?) -> Bool {
        guard let responder else { return false }
        if responder === findField || responder === replaceField { return true }
        if let editor = responder as? NSTextView, editor.isFieldEditor {
            return editor.delegate === findField || editor.delegate === replaceField
        }
        return false
    }

    public func isFindFieldFocused(_ responder: NSResponder?) -> Bool {
        guard let responder, let findField else { return false }
        if responder === findField { return true }
        if let editor = responder as? NSTextView, editor.isFieldEditor {
            return editor.delegate === findField
        }
        return false
    }
    #endif
}

/// The last thing searched for, shared by every find bar: the macOS `.find` pasteboard, or the
/// app's own memory on iPad, which has no such pasteboard.
@MainActor
public enum FindPasteboard {
    #if canImport(AppKit)
    public static func read() -> String? {
        NSPasteboard(name: .find).string(forType: .string)
    }

    public static func write(_ string: String) {
        guard !string.isEmpty else { return }
        let pasteboard = NSPasteboard(name: .find)
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }
    #else
    private static var shared: String?

    public static func read() -> String? { shared }

    public static func write(_ string: String) {
        if !string.isEmpty { shared = string }
    }
    #endif
}

public enum FindFeedback {
    /// The system beep on the Mac. iPad has none; the bar's status already says there are no matches.
    @MainActor public static func beep() {
        #if canImport(AppKit)
        NSSound.beep()
        #endif
    }
}

public extension Color {
    #if canImport(AppKit)
    static var findHighlight: Color { Color(nsColor: .findHighlightColor) }
    #else
    static var findHighlight: Color { Color(uiColor: .findHighlightColor) }
    #endif
}

#if !canImport(AppKit)
public extension UIColor {
    /// The Mac's find highlight.
    static var findHighlightColor: UIColor { .systemYellow }
}
#endif

/// What the in-page find bar drives: a file buffer (Find & Replace) or any searchable pane (Find only).
@MainActor
public protocol FindBarController: AnyObject {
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

public extension FindBarController {
    var supportsReplace: Bool { false }
    var supportsUseSelectionForFind: Bool { false }
    var findDisplayName: String? { nil }
    func useSelectionForFind() {}
    func replaceCurrentMatch() {}
    func replaceAllMatches() {}
    func countMatchesForUnifiedInput(pattern: String) -> DocumentMatchCount? { nil }
}

/// The bar's control sizes: the Mac's, and larger ones for touch.
private enum FindBarMetrics {
    #if os(iOS)
    static let button: CGFloat = 32
    static let field: CGFloat = 30
    static let toggle: CGFloat = 26
    #else
    static let button: CGFloat = 24
    static let field: CGFloat = 22
    static let toggle: CGFloat = 20
    #endif
}

/// Modern in-page Find & Replace bar placed above `TextEditorView` inside `FileEditor` (and
/// above a chat's transcript, without Replace), matching `FindInFilesView`'s controls and
/// spanning the full pane width (including the gutter).
public struct EditorFindBar: View {
    let buffer: any FindBarController
    @ObservedObject var state: EditorFindState
    let title: String
    @Environment(\.isOccludedByPopup) private var isOccluded
    @StateObject private var fit = Fit()

    private final class Fit: ObservableObject {
        /// Too narrow for the option buttons beside the field on iPad, which puts them in a menu.
        @Published var isNarrow = false
        /// Too narrow for one row: the controls go below the field.
        @Published var isCompact = false
    }

    public init(buffer: any FindBarController, state: EditorFindState, title: String = "Find in Page") {
        self.buffer = buffer
        self.state = state
        self.title = title
    }

    public var body: some View {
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
        #if os(macOS)
        .onExitCommand { buffer.closeFind() }
        #endif
        // Measures the pane, not controls that are wider than it.
        .frame(minWidth: 0, maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if fit.isNarrow != (width < 520) { fit.isNarrow = width < 520 }
            if fit.isCompact != (width < 420) { fit.isCompact = width < 420 }
        }
        .onChange(of: state.isCaseSensitive) { buffer.updateFindMatches(jumpToNearest: true) }
        .onChange(of: state.isWholeWord) { buffer.updateFindMatches(jumpToNearest: true) }
        .onChange(of: state.isRegex) { buffer.updateFindMatches(jumpToNearest: true) }
    }

    private var findRow: some View {
        VStack(spacing: 4) {
            findFieldRow
            if fit.isCompact {
                // The count gives way before the buttons do.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 2) {
                        matchStatus
                        Spacer(minLength: 0)
                        options
                        stepButtons
                    }
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        options
                        stepButtons
                    }
                }
            }
        }
        .padding(.horizontal, fit.isCompact ? 8 : 12)
        .padding(.vertical, 8)
    }

    private var findFieldRow: some View {
        HStack(spacing: fit.isCompact ? 4 : 6) {
            if buffer.supportsReplace {
                FindBarIconButton(
                    symbol: state.showReplace ? "chevron.down" : "chevron.right",
                    symbolSize: 10,
                    symbolWeight: .semibold,
                    size: CGSize(width: FindBarMetrics.toggle, height: FindBarMetrics.field),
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

            if !fit.isCompact {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13))
                    .foregroundStyle(.paneSecondary)
                    .frame(width: 14)
            }

            FindSearchField(
                text: $state.queryText,
                placeholder: "Find…",
                focusRequest: state.findFocusRequest,
                canAutoFocus: !isOccluded && !state.focusesReplace,
                accessibilityID: "PreEditorFindQueryField",
                onTextChanged: { buffer.findQueryChanged() },
                onSubmit: { buffer.findNext() },
                onShiftSubmit: { buffer.findPrevious() },
                onEscape: { buffer.closeFind() },
                onTab: state.showReplace && buffer.supportsReplace ? { state.replaceFocusRequest += 1 } : nil,
                onRegisterField: { state.findField = $0 }
            )
            .frame(minWidth: fit.isCompact ? 24 : 60, maxWidth: .infinity, minHeight: FindBarMetrics.field, maxHeight: FindBarMetrics.field)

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

            if !fit.isCompact {
                matchStatus
                options
                stepButtons
            }

            FindBarIconButton(
                symbol: "xmark",
                symbolSize: 11,
                symbolWeight: .medium,
                size: CGSize(width: FindBarMetrics.button, height: FindBarMetrics.button),
                help: "Close Find (Esc)",
                accessibilityLabel: "Close Find",
                accessibilityID: "PreEditorFindCloseButton"
            ) {
                buffer.closeFind()
            }
            .fixedSize()
        }
    }

    @ViewBuilder private var matchStatus: some View {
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
    }

    private var stepButtons: some View {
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
    }

    @ViewBuilder private var options: some View {
        #if os(iOS)
        if fit.isNarrow { optionsMenu } else { optionButtons }
        #else
        optionButtons
        #endif
    }

    #if os(iOS)
    private var optionsMenu: some View {
        Menu {
            Toggle("Match Case", isOn: $state.isCaseSensitive)
            Toggle("Match Whole Word", isOn: $state.isWholeWord)
            Toggle("Use Regular Expression", isOn: $state.isRegex)
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 13))
                .foregroundStyle(state.options == DocumentSearchOptions() ? Color.paneSecondary : .accentColor)
                .frame(width: FindBarMetrics.button, height: FindBarMetrics.button)
                .contentShape(Rectangle())
        }
        .fixedSize()
        .accessibilityLabel("Find Options")
    }
    #endif

    private var optionButtons: some View {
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
    }

    private var replaceRow: some View {
        VStack(alignment: .trailing, spacing: 6) {
            replaceFieldRow
            if fit.isCompact { replaceButtons }
        }
        .padding(.horizontal, fit.isCompact ? 8 : 12)
        .padding(.vertical, 7)
        .background(.background.secondary)
    }

    private var replaceFieldRow: some View {
        HStack(spacing: 6) {
            if !fit.isCompact {
                Color.clear.frame(width: FindBarMetrics.toggle, height: 1)

                Image(systemName: "arrow.turn.down.right")
                    .font(.system(size: 12))
                    .foregroundStyle(.paneSecondary)
                    .frame(width: 14)
            }

            HStack(spacing: 4) {
                FindSearchField(
                    text: $state.replacementText,
                    placeholder: "Replace…",
                    focusRequest: state.replaceFocusRequest,
                    canAutoFocus: !isOccluded && state.focusesReplace,
                    accessibilityID: "PreEditorReplaceField",
                    onTextChanged: {},
                    onSubmit: { buffer.replaceCurrentMatch() },
                    onEscape: { buffer.closeFind() },
                    onBacktab: { state.findFocusRequest += 1 },
                    onRegisterField: { state.replaceField = $0 }
                )
                .frame(minWidth: fit.isCompact ? 24 : 60, maxWidth: .infinity, minHeight: FindBarMetrics.field - 2, maxHeight: FindBarMetrics.field - 2)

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

            if !fit.isCompact { replaceButtons }
        }
    }

    private var replaceButtons: some View {
        HStack(spacing: 6) {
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
    var size = CGSize(width: FindBarMetrics.button, height: FindBarMetrics.button)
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
                .frame(height: FindBarMetrics.button)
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

public struct FindOptionButton: View {
    let label: String
    let help: String
    @Binding var isOn: Bool
    let underlined: Bool
    let accessibilityID: String?
    @StateObject private var hover = HoverState()

    public init(label: String, help: String, isOn: Binding<Bool>, underlined: Bool = false, accessibilityID: String? = nil) {
        self.label = label
        self.help = help
        _isOn = isOn
        self.underlined = underlined
        self.accessibilityID = accessibilityID
    }

    public var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Text(label)
                .font(.system(size: 11, weight: isOn ? .semibold : .medium, design: .monospaced))
                .underline(underlined)
                .foregroundStyle(isOn ? Color.accentColor : .secondary)
                .frame(minWidth: FindBarMetrics.button, minHeight: FindBarMetrics.field)
                .padding(.horizontal, 4)
                .background {
                    let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
                    shape
                        .fill(
                            isOn ? AnyShapeStyle(Color.accentColor.opacity(0.18))
                                : hover.isHovering ? AnyShapeStyle(.fill.tertiary)
                                : AnyShapeStyle(.clear)
                        )
                        .overlay {
                            if isOn {
                                shape.strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 0.5)
                            }
                        }
                }
                .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovering = $0 }
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier(accessibilityID ?? "")
    }
}
