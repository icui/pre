import EditorCore
import SwiftUI

/// Which commit box on a host has the keyboard, so ⌘Return commits there and not here.
private struct HostCommitBoxKey: FocusedValueKey { typealias Value = String }

public extension FocusedValues {
    var hostCommitBox: String? {
        get { self[HostCommitBoxKey.self] }
        set { self[HostCommitBoxKey.self] = newValue }
    }
}

/// A drafted message for a commit box: the sparkle button and the gray suggestion.
public struct CommitMessageDraft {
    let suggested: String?
    let isBusy: Bool
    /// Why there's nothing to draft from, or nil.
    let unavailable: String?
    let isDisabled: Bool
    let generate: () -> Void

    public init(suggested: String?, isBusy: Bool, unavailable: String?, isDisabled: Bool, generate: @escaping () -> Void) {
        self.suggested = suggested
        self.isBusy = isBusy
        self.unavailable = unavailable
        self.isDisabled = isDisabled
        self.generate = generate
    }
}

/// The commit box used for the files here, a host's synced copy and a host's worktrees: the
/// message, the controls (two `leading` ones, the sparkle button, the options menu, the commit
/// button), and a line saying what the commit does.
public struct CommitMessageBox<Leading: View, Options: View, Caption: View>: View {
    @Binding var message: String
    let placeholder: String
    let draft: CommitMessageDraft?
    let buttonTitle: String
    let isDisabled: Bool
    let optionsDisabled: Bool
    /// The host place this box commits in, or nil for the files here.
    let hostBox: String?
    /// Takes ⌘Return while no host's box has the keyboard.
    let isDefault: Bool
    let shortcutEnabled: Bool
    let autoFocus: Bool
    let identifier: String
    let commit: () -> Void
    let leading: Leading
    let options: Options
    let caption: Caption
    @FocusState private var isFocused: Bool
    @FocusedValue(\.hostCommitBox) private var focusedHostBox

    public init(message: Binding<String>, placeholder: String = "Commit message", draft: CommitMessageDraft? = nil,
                buttonTitle: String = "Commit", isDisabled: Bool, optionsDisabled: Bool = false,
                hostBox: String? = nil, isDefault: Bool = false, shortcutEnabled: Bool = true, autoFocus: Bool = false,
                identifier: String, commit: @escaping () -> Void,
                @ViewBuilder leading: () -> Leading, @ViewBuilder options: () -> Options, @ViewBuilder caption: () -> Caption) {
        _message = message
        self.placeholder = placeholder
        self.draft = draft
        self.buttonTitle = buttonTitle
        self.isDisabled = isDisabled
        self.optionsDisabled = optionsDisabled
        self.hostBox = hostBox
        self.isDefault = isDefault
        self.shortcutEnabled = shortcutEnabled
        self.autoFocus = autoFocus
        self.identifier = identifier
        self.commit = commit
        self.leading = leading()
        self.options = options()
        self.caption = caption()
    }

    private var takesShortcut: Bool {
        shortcutEnabled && (hostBox != nil && isFocused || isDefault && focusedHostBox == nil)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                if message.isEmpty {
                    Text(draft?.suggested ?? placeholder)
                        .foregroundStyle(PaneColors.placeholder)
                        .lineLimit(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .allowsHitTesting(false)
                }
                TextField("", text: $message, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...8)
                    .focused($isFocused)
                    .focusedValue(\.hostCommitBox, hostBox)
                    .accessibilityLabel("Commit message")
                    .accessibilityValue(message.isEmpty ? (draft?.suggested ?? "") : message)
                    .accessibilityIdentifier(identifier + "Message")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .paneInputSurface(isFocused: isFocused, cornerRadius: 6)
            .contentShape(Rectangle())
            .onTapGesture { isFocused = true }
            GitCommitControlsLayout {
                leading
                HStack(spacing: 10) {
                    if let draft { sparkle(draft) }
                    Menu { options } label: { Image(systemName: "ellipsis.circle") }
                        .borderlessMenu()
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .disabled(optionsDisabled)
                        .help("Commit options")
                        .accessibilityLabel("Commit options")
                }
                .fixedSize()
                // On iPad, plain buttons in one List row all act on a tap anywhere in it.
                Button(buttonTitle, action: commit)
                    .buttonStyle(.bordered)
                    .fixedSize()
                    .keyboardShortcut(takesShortcut ? KeyboardShortcut(.return, modifiers: .command) : nil)
                    .disabled(isDisabled)
                    .help(takesShortcut ? "\(buttonTitle) (⌘Return)" : buttonTitle)
                    .accessibilityIdentifier(identifier)
            }
            caption
                .font(.caption)
                .foregroundStyle(.paneSecondary)
        }
        .padding(.vertical, 4)
        .onAppear { if autoFocus { isFocused = true } }
    }

    private func sparkle(_ draft: CommitMessageDraft) -> some View {
        Button {
            draft.generate()
            if draft.suggested != nil { isFocused = true }
        } label: {
            if draft.isBusy {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.7)
                    .frame(width: 16, height: 16)
            } else {
                Image(systemName: "sparkles")
            }
        }
        .buttonStyle(.borderless)
        .disabled(draft.unavailable != nil || draft.isDisabled)
        .help(draft.isBusy ? "Generating commit message…"
              : draft.unavailable ?? (draft.suggested != nil ? "Insert suggested commit message to edit"
                                      : "Generate commit message with on-device model"))
        .accessibilityLabel("Generate commit message")
        .accessibilityIdentifier(identifier + "Generate")
    }
}

/// Stands in for the scope menu and Amend, which a commit on a host doesn't have.
public struct NoCommitScope: View {
    public init() {}
    public var body: some View {
        Color.clear.frame(width: 0, height: 0)
        Color.clear.frame(width: 0, height: 0)
    }
}
