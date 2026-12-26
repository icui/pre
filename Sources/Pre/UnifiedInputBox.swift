import AppKit
import EditorCore
import PreWorkspaceUI
import SwiftUI

/// The single place to search, create and run, centered in the main area's title bar.
/// While idle it shows the window title centered, as VS Code's command center does, so the
/// title bar names the window only once. Focusing it opens deterministic search results.
struct UnifiedInputBox: View {
    @ObservedObject var model: WorkspaceWindowModel
    @Binding var text: String
    let title: String
    let fieldWidth: CGFloat
    /// Changes when Go › Command Bar (⌘L) or Go to Line asks for focus.
    var focusRequest: Int
    @StateObject private var field = InputFieldState()

    private var isIdle: Bool { text.isEmpty && !field.isFocused }

    // No icon: a magnifier undersells the box (it also runs, creates and takes intent),
    // and a ⌘ always shown in the title bar read like a stray shortcut label.
    static let horizontalPadding: CGFloat = 10
    static let height: CGFloat = 28

    var body: some View {
        InputTextField(text: $text, placeholder: "Search, create, run",
                       showsPlaceholder: !isIdle, state: field, model: model, fieldWidth: fieldWidth)
            .overlay {
                if isIdle {
                    Text(title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                        .allowsHitTesting(false)
                }
            }
            .padding(.horizontal, Self.horizontalPadding)
            .frame(width: fieldWidth, height: Self.height)
            .background {
                RoundedRectangle(cornerRadius: 8).fill(.fill.quaternary)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(field.isFocused ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator),
                                  lineWidth: field.isFocused ? 2 : 0.5)
            }
            .contentShape(.rect)
            .onTapGesture { field.focus() }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { _ in
                field.repositionResults?()
            }
            .onChange(of: focusRequest) {
                let prefill = text
                DispatchQueue.main.async {
                    field.focus(prefill: prefill.isEmpty ? nil : prefill)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Unified input")
            .accessibilityValue(text.isEmpty ? title : text)
    }
}

@MainActor
final class InputFieldState: ObservableObject {
    @Published var isFocused = false
    weak var textField: NSTextField?
    var repositionResults: (() -> Void)?
    var refreshResults: (() -> Void)?

    /// The field sits in the toolbar's own hosting view, so `@FocusState` can't take focus
    /// from the sidebar list or a text view; making it first responder directly can.
    func focus(prefill: String? = nil) {
        guard let textField, let window = textField.window else { return }
        if let prefill {
            textField.stringValue = prefill
        }
        if window.firstResponder !== textField.currentEditor() {
            window.makeFirstResponder(textField)
        }
        if let prefill, let editor = textField.currentEditor() {
            editor.selectedRange = NSRange(location: (prefill as NSString).length, length: 0)
        }
        refreshResults?()
    }
}

/// A borderless AppKit text field. Escape clears it and gives focus back; clicking outside
/// the box gives focus back and keeps the text.
private struct InputTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    /// Off while idle, when the box shows the window title instead. The cell skips drawing
    /// the placeholder rather than the placeholder being changed: changing it as the field
    /// took focus ended the editing session. Hiding the field with opacity would drop it
    /// from the accessibility tree.
    let showsPlaceholder: Bool
    let state: InputFieldState
    let model: WorkspaceWindowModel
    let fieldWidth: CGFloat

    func makeNSView(context: Context) -> NSTextField {
        let field = FocusReportingTextField()
        field.cell = PlaceholderCell(textCell: "")
        field.isEditable = true
        field.isSelectable = true
        field.onFocus = { [weak coordinator = context.coordinator] in coordinator?.beginSearch() }
        context.coordinator.results.choose = { [weak coordinator = context.coordinator, weak field] match in
            guard let field else { return }
            coordinator?.choose(match, in: field)
        }
        context.coordinator.results.chooseIntent = { [weak coordinator = context.coordinator, weak field] preview in
            guard let field else { return }
            coordinator?.chooseIntent(preview, in: field)
        }
        state.repositionResults = { [weak coordinator = context.coordinator, weak field] in
            guard let coordinator, coordinator.results.isShown, let field else { return }
            coordinator.results.position(at: field, width: coordinator.parent.fieldWidth)
        }
        state.refreshResults = { [weak coordinator = context.coordinator] in
            guard let coordinator, coordinator.parent.state.isFocused else { return }
            coordinator.refresh()
        }
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.usesSingleLineMode = true
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        state.textField = field
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        if field.placeholderString != placeholder { field.placeholderString = placeholder }
        if let cell = field.cell as? PlaceholderCell, cell.showsPlaceholder != showsPlaceholder {
            cell.showsPlaceholder = showsPlaceholder
            field.needsDisplay = true
        }
        state.textField = field
    }

    final class PlaceholderCell: NSTextFieldCell {
        var showsPlaceholder = true
        override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
            if !showsPlaceholder, stringValue.isEmpty { return }
            super.drawInterior(withFrame: cellFrame, in: controlView)
        }
    }

    final class FocusReportingTextField: NSTextField, UnifiedInputField {
        var onFocus: (() -> Void)?
        /// What last had focus other than this field, so Escape can hand focus back (an
        /// editor keeps its selection) instead of leaving nothing focused. Watched on the
        /// window, because by the time `becomeFirstResponder` runs the window has already
        /// taken focus from the previous responder.
        weak var previousResponder: NSResponder?
        private var observation: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let old = fallback.host, old.nextResponder === fallback {
                old.nextResponder = fallback.nextResponder
            }
            if let window {
                fallback.field = self
                fallback.host = window
                fallback.nextResponder = window.nextResponder
                window.nextResponder = fallback
            }
            installClickMonitor()
            observation = window?.observe(\.firstResponder, options: [.new]) { [weak self] window, _ in
                MainActor.assumeIsolated {
                    guard let self, var responder = window.firstResponder else { return }
                    if let editor = responder as? NSTextView, editor.isFieldEditor {
                        guard let owner = editor.delegate as? NSView else { return }
                        responder = owner
                    }
                    guard responder !== self else { return }
                    self.previousResponder = responder
                }
            }
        }

        private let fallback = TypingResponder()

        final class TypingResponder: NSResponder {
            weak var host: NSWindow?
            weak var field: NSTextField?

            override func keyDown(with event: NSEvent) {
                guard event.isUnifiedInputText,
                      let host, host.attachedSheet == nil, let field,
                      host.firstResponder !== field.currentEditor(),
                      host.makeFirstResponder(field), let editor = field.currentEditor() else {
                    super.keyDown(with: event)
                    return
                }
                editor.keyDown(with: event)
            }
        }

        private var clickMonitor: Any?

        /// The whole rounded box in window coordinates: the field plus its padding.
        private var boxRectInWindow: NSRect {
            let field = convert(bounds, to: nil)
            let leading = UnifiedInputBox.horizontalPadding
            return NSRect(x: field.minX - leading, y: field.midY - UnifiedInputBox.height / 2,
                          width: field.width + leading + UnifiedInputBox.horizontalPadding,
                          height: UnifiedInputBox.height)
        }

        private var isEditing: Bool { (window?.firstResponder as? NSTextView)?.delegate === self }

        /// Ends editing and gives focus back to what had it before (an editor keeps its
        /// selection), or to the window when that is gone.
        func returnFocus() {
            guard let window else { return }
            if let view = previousResponder as? NSView, view.window === window {
                window.makeFirstResponder(view)
            } else {
                window.makeFirstResponder(nil)
            }
        }

        /// A click anywhere outside the box (blank title bar included) ends editing, keeping
        /// the text. Checked after the click is handled, so a click that focuses something
        /// itself (the editor, a sidebar row) wins.
        private func installClickMonitor() {
            if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
            clickMonitor = nil
            guard window != nil else { return }
            clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, let window = self.window, event.window === window, self.isEditing,
                          !self.boxRectInWindow.contains(event.locationInWindow) else { return }
                    DispatchQueue.main.async {
                        if self.isEditing { self.returnFocus() }
                    }
                }
                return event
            }
        }

        override func becomeFirstResponder() -> Bool {
            let became = super.becomeFirstResponder()
            if became { onFocus?() }
            return became
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        let results = CommandResultsPopover()
        private var menus: [UnifiedMatch] = []
        private var files: [QuickOpenFile] = []
        private var scan: Task<[QuickOpenFile], Never>?
        private var request: Task<Void, Never>?
        private var catalogRefresh: Task<Void, Never>?
        private var prewarmTask: Task<Void, Never>?
        private var intentDebounceTask: Task<Void, Never>?
        private var intentInferenceTask: Task<Void, Never>?
        private var currentIntentQuery = ""
        private var currentIntentPreview: IntentPreview?
        /// An "Ask about Pre" answer, shown instead of a suggested action for questions the Guide covers.
        private var currentHelpAnswer: HelpAnswer?
        private var hasIntentResult: Bool { currentIntentPreview != nil || currentHelpAnswer != nil }
        private var isIntentLoading = false
        private var intentRequestedExplicitly = false
        private var intentNoActionQuery: String?
        private var dismissed = false

        func beginSearch() {
            guard !parent.state.isFocused else { return }
            let nativeItems = NSApp.mainMenu.map { UnifiedMatch.menuItems($0) } ?? []
            menus = parent.model.searchableCommands(nativeItems: nativeItems,
                terminalFocused: (parent.state.textField as? FocusReportingTextField)?.previousResponder is PreTerminalView)
            files = []
            dismissed = false
            let roots = [parent.model.mainFolder].compactMap { $0 } + parent.model.folders.references
            let scan = Task.detached(priority: .utility) { QuickOpenFile.collect(roots, folders: true) }
            self.scan = scan
            parent.state.isFocused = true

            // Prewarm the on-device AFM3 session while the user types so intent prediction
            // responds faster on both automatic pause and explicit Tab trigger.
            if parent.model.intelligenceAvailability.isAvailable {
                let provider = parent.model.intelligenceProvider
                let baseRequest = parent.model.makeIntentPreviewRequest(query: "", menus: menus)
                prewarmTask?.cancel()
                prewarmTask = Task.detached(priority: .utility) {
                    await provider.prewarmIntentClassifier(for: baseRequest)
                }
            }

            refresh()
            if parent.model.mainFolder != nil {
                let codexHome = parent.model.agentProfile?.configFolder(for: .codex)
                catalogRefresh = Task {
                    await AgentModelStore.shared.refreshCodexCatalog(codexHome: codexHome)
                    guard !Task.isCancelled, !dismissed else { return }
                    refresh(preserveSelection: true)
                }
            }
            request = Task {
                let indexed = await scan.value
                guard !Task.isCancelled else { return }
                files = indexed
                if !dismissed { refresh(preserveSelection: true) }
            }
        }

        private func resetIntentState() {
            intentDebounceTask?.cancel()
            intentDebounceTask = nil
            intentInferenceTask?.cancel()
            intentInferenceTask = nil
            currentIntentQuery = ""
            currentIntentPreview = nil
            currentHelpAnswer = nil
            isIntentLoading = false
            intentRequestedExplicitly = false
            intentNoActionQuery = nil
        }

        func refresh(preserveSelection: Bool = false) {
            guard let field = parent.state.textField else { return }
            let query = field.stringValue
            let matches = parent.model.matches(for: query, menus: menus, files: files)
            let availability = parent.model.intelligenceAvailability
            let autoTrigger = parent.model.settings.bool(for: .intelligenceIntentAutoTrigger)

            if query != currentIntentQuery || !availability.isAvailable {
                intentDebounceTask?.cancel()
                intentDebounceTask = nil
                intentInferenceTask?.cancel()
                intentInferenceTask = nil
                currentIntentPreview = nil
            currentHelpAnswer = nil
                isIntentLoading = false
                intentRequestedExplicitly = false
                if query != currentIntentQuery {
                    intentNoActionQuery = nil
                }
            }

            let noMatchNote: String? = {
                guard matches.isEmpty, !hasIntentResult, !isIntentLoading,
                      IntentPreviewRequest.isEligibleFreeFormQuery(query) else { return nil }
                if !availability.isAvailable {
                    if availability == .disabledInSettings {
                        return "No matching commands or files. On-device intelligence is off; use $ for Terminal or / for commands."
                    }
                    return "No matching commands or files. Use $ for Terminal or / for commands."
                }
                if intentNoActionQuery == query {
                    return "No matching commands, files, or suggested action."
                }
                if !autoTrigger {
                    return "No matching commands or files. Press Tab to interpret with on-device intelligence."
                }
                return nil
            }()

            results.update(
                matches,
                intentPreview: currentIntentPreview,
                isIntentLoading: isIntentLoading,
                helpAnswer: currentHelpAnswer.map { ($0, parent.model.helpAnswerActions(for: $0)) },
                noMatchNote: noMatchNote,
                at: field,
                width: parent.fieldWidth,
                preserveSelection: preserveSelection
            )

            scheduleAutoIntentIfNeeded(for: query, availability: availability, autoTrigger: autoTrigger)
        }

        private func scheduleAutoIntentIfNeeded(
            for query: String,
            availability: InterfaceModelAvailability,
            autoTrigger: Bool
        ) {
            guard availability.isAvailable, IntentPreviewRequest.isEligibleFreeFormQuery(query) else {
                resetIntentState()
                return
            }
            guard autoTrigger else {
                if query != currentIntentQuery {
                    currentIntentQuery = query
                }
                return
            }
            if query == currentIntentQuery && (
                intentDebounceTask != nil
                || intentInferenceTask != nil
                || isIntentLoading
                || hasIntentResult
                || intentNoActionQuery == query
            ) {
                return
            }
            intentDebounceTask?.cancel()
            intentInferenceTask?.cancel()
            intentInferenceTask = nil
            currentIntentQuery = query
            currentIntentPreview = nil
            currentHelpAnswer = nil
            isIntentLoading = false
            intentRequestedExplicitly = false
            intentNoActionQuery = nil

            intentDebounceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled, let self, self.parent.state.isFocused, !self.dismissed,
                      self.parent.state.textField?.stringValue == query else { return }
                self.intentDebounceTask = nil
                self.startIntentInference(for: query)
            }
        }

        private func startIntentInference(for query: String) {
            let provider = parent.model.intelligenceProvider
            let intentRequest = parent.model.makeIntentPreviewRequest(query: query, menus: menus)
            // A question Pre Help covers gets an answer; anything else, a suggested action.
            let helpPassages = parent.model.helpSelector.passages(for: query, limit: 2, minimumDistinctWords: 1)
            let helpRequest = HelpAnswerRequest(question: query, passages: helpPassages)
            intentInferenceTask?.cancel()
            currentIntentQuery = query
            intentInferenceTask = Task { @MainActor [weak self] in
                let (answer, preview) = await Task.detached(priority: .userInitiated) { () -> (HelpAnswer?, IntentPreview?) in
                    if let helpRequest, let answer = await provider.answerHelpQuestion(helpRequest) {
                        return (answer, nil)
                    }
                    return (nil, await provider.classifyIntent(intentRequest))
                }.value

                guard !Task.isCancelled, let self, self.parent.state.isFocused, !self.dismissed,
                      self.parent.state.textField?.stringValue == query else { return }
                self.intentInferenceTask = nil
                let shouldSelectIntent = self.intentRequestedExplicitly
                self.intentRequestedExplicitly = false
                self.isIntentLoading = false

                if let answer {
                    self.currentHelpAnswer = answer
                    self.intentNoActionQuery = nil
                    self.refresh(preserveSelection: true)
                    if shouldSelectIntent {
                        _ = self.results.selectIntentPreview()
                    }
                } else if let preview {
                    self.currentIntentPreview = preview
                    self.intentNoActionQuery = nil
                    self.refresh(preserveSelection: true)
                    if shouldSelectIntent {
                        _ = self.results.selectIntentPreview()
                    }
                } else {
                    self.intentNoActionQuery = query
                    self.refresh(preserveSelection: true)
                }
            }
        }

        /// Explicit Tab trigger: jumps to an existing Intent Preview, or bypasses the 180 ms
        /// debounce (reusing any in-flight classification for the same query) and shows an
        /// immediate loading row until the suggestion arrives and auto-selects.
        private func triggerIntentWithTab() -> Bool {
            guard let field = parent.state.textField else { return false }
            let query = field.stringValue
            let availability = parent.model.intelligenceAvailability
            guard availability.isAvailable, IntentPreviewRequest.isEligibleFreeFormQuery(query) else {
                return false
            }

            dismissed = false
            if hasIntentResult && currentIntentQuery == query {
                if !results.isShown {
                    refresh(preserveSelection: false)
                }
                return results.selectIntentPreview()
            }

            intentRequestedExplicitly = true
            isIntentLoading = true
            intentNoActionQuery = nil
            intentDebounceTask?.cancel()
            intentDebounceTask = nil

            if intentInferenceTask != nil && currentIntentQuery == query {
                // Attach to the already running inference instead of restarting it.
                refresh(preserveSelection: true)
            } else {
                currentIntentQuery = query
                currentIntentPreview = nil
            currentHelpAnswer = nil
                startIntentInference(for: query)
                refresh(preserveSelection: true)
            }
            return true
        }

        func choose(_ match: UnifiedMatch, in field: FocusReportingTextField) {
            if match.id.commandID == "goToLine.hint" {
                match.run()
                return
            }
            let alternate = NSApp.currentEvent?.modifierFlags.contains(.option) == true
            resetIntentState()
            results.close()
            parent.text = ""
            field.stringValue = ""
            field.returnFocus()
            if alternate, let runAlternate = match.runAlternate {
                runAlternate()
            } else {
                match.run()
            }
        }

        func chooseIntent(_ preview: IntentPreview, in field: FocusReportingTextField) {
            resetIntentState()
            results.close()
            parent.text = ""
            field.stringValue = ""
            field.returnFocus()
            parent.model.confirmIntentPreview(preview, menus: menus)
        }

        var parent: InputTextField
        init(parent: InputTextField) { self.parent = parent }

        func controlTextDidEndEditing(_ notification: Notification) {
            results.close()
            request?.cancel()
            catalogRefresh?.cancel()
            prewarmTask?.cancel()
            prewarmTask = nil
            resetIntentState()
            scan?.cancel()
            scan = nil
            parent.state.isFocused = false
        }
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
            dismissed = false
            refresh()
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            if selector == #selector(NSResponder.insertTab(_:)) {
                return triggerIntentWithTab()
            }
            if results.isShown {
                switch selector {
                case #selector(NSResponder.moveUp(_:)): results.move(-1)
                case #selector(NSResponder.moveDown(_:)): results.move(1)
                case #selector(NSResponder.insertNewline(_:)),
                     #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                    results.accept()
                case #selector(NSResponder.cancelOperation(_:)):
                    dismissed = true
                    resetIntentState()
                    results.close()
                default: return false
                }
                return true
            }
            guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
            resetIntentState()
            parent.text = ""
            control.stringValue = ""
            (control as? FocusReportingTextField)?.returnFocus()
            return true
        }
    }
}

extension NSEvent {
    var isUnifiedInputText: Bool {
        guard type == .keyDown, modifierFlags.intersection([.command, .control, .function]).isEmpty,
              let characters = charactersIgnoringModifiers, !characters.isEmpty else { return false }
        return characters.rangeOfCharacter(from: .controlCharacters) == nil
    }
}

extension NSEvent {
    /// Just type: sends typed text to the window's input box, keeping the original event for
    /// the input method. False when this isn't typed text or the window has no input box.
    @MainActor func forwardToUnifiedInput() -> Bool {
        guard type == .keyDown, isUnifiedInputText,
              let responder = window?.nextResponder as? InputTextField.FocusReportingTextField.TypingResponder else { return false }
        responder.keyDown(with: self)
        return true
    }
}

extension View {
    /// A selectable patch has no insertion point. Pass its text events to the same
    /// window responder used by Home, keeping the original event for the input method.
    func forwardReadOnlyTyping() -> some View {
        onKeyPress(phases: [.down, .repeat]) { _ in
            guard let event = NSApp.currentEvent, event.isUnifiedInputText,
                  let window = event.window,
                  let responder = window.nextResponder as? InputTextField.FocusReportingTextField.TypingResponder else { return .ignored }
            if let textView = window.firstResponder as? NSTextView, textView.isEditable {
                return .ignored
            }
            if window.firstResponder is NSTextField {
                return .ignored
            }
            responder.keyDown(with: event)
            return .handled
        }
    }
}
