import EditorCore
import SwiftUI

// `@State` is unavailable with the Command Line Tools (see the native-editor skill).
@MainActor
private final class PlanDraft: ObservableObject {
    @Published var text: String
    init(_ text: String) { self.text = text }
}

/// A text field of the plan. Typing stays in the field, with its own undo, and is saved as one
/// `PlanOperation` on Return, when the field loses the keyboard, or when it leaves the screen.
struct PlanTextField: View {
    let value: String
    let prompt: String
    let alignment: TextAlignment
    var focus: FocusState<Bool>.Binding?
    let commit: (String) -> Void
    @StateObject private var draft: PlanDraft
    @FocusState private var isFocusedHere: Bool

    init(_ value: String, prompt: String, alignment: TextAlignment = .leading, focus: FocusState<Bool>.Binding? = nil,
         commit: @escaping (String) -> Void) {
        self.value = value
        self.prompt = prompt
        self.alignment = alignment
        self.focus = focus
        self.commit = commit
        _draft = StateObject(wrappedValue: PlanDraft(value))
    }

    private var isFocused: FocusState<Bool>.Binding { focus ?? $isFocusedHere }

    var body: some View {
        TextField(prompt, text: $draft.text, prompt: Text(prompt).foregroundStyle(PaneColors.placeholder))
            .labelsHidden()
            .textFieldStyle(.plain)
            .multilineTextAlignment(alignment)
            .focused(isFocused)
            .onSubmit(save)
            .modifier(PlanDraftSaving(value: value, draft: draft, isFocused: isFocused.wrappedValue, save: save))
    }

    private func save() {
        if draft.text != value { commit(draft.text) }
    }
}

/// Several lines of the plan's Markdown, saved like `PlanTextField`. It grows with its text.
struct PlanTextEditor: View {
    let value: String
    let prompt: String
    let minLines: Int
    let commit: (String) -> Void
    @StateObject private var draft: PlanDraft
    @FocusState private var isFocused: Bool

    init(_ value: String, prompt: String, minLines: Int = 2, commit: @escaping (String) -> Void) {
        self.value = value
        self.prompt = prompt
        self.minLines = minLines
        self.commit = commit
        _draft = StateObject(wrappedValue: PlanDraft(value))
    }

    // Where the text view draws its text, so it lines up with the other rows.
    #if os(iOS)
    private static let inset = EdgeInsets(top: 8, leading: 5, bottom: 8, trailing: 5)
    #else
    private static let inset = EdgeInsets(top: 0, leading: 5, bottom: 0, trailing: 5)
    #endif

    var body: some View {
        // The text sizes the row; the editor over it never scrolls by itself.
        ZStack(alignment: .topLeading) {
            Text(verbatim: String(repeating: "\n", count: minLines - 1)).hidden()
            Text(draft.text.isEmpty ? prompt : draft.text + "\u{200B}")
                .foregroundStyle(draft.text.isEmpty ? PaneColors.placeholder : .clear)
                .fixedSize(horizontal: false, vertical: true)
        }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .accessibilityHidden(true)
            .overlay {
                TextEditor(text: $draft.text)
                    .scrollContentBackground(.hidden)
                    .scrollDisabled(true)
                    .focused($isFocused)
                    .accessibilityLabel(prompt)
                    .padding(.top, -Self.inset.top)
                    .padding(.leading, -Self.inset.leading)
                    .padding(.bottom, -Self.inset.bottom)
                    .padding(.trailing, -Self.inset.trailing)
            }
            .font(.body)
            .modifier(PlanDraftSaving(value: value, draft: draft, isFocused: isFocused, save: save))
    }

    private func save() {
        if draft.text != value { commit(draft.text) }
    }
}

/// Follows the plan while the field isn't being edited, and saves the draft when editing ends.
private struct PlanDraftSaving: ViewModifier {
    let value: String
    @ObservedObject var draft: PlanDraft
    let isFocused: Bool
    let save: () -> Void
    #if os(iOS)
    @Environment(\.scenePhase) private var scenePhase
    #endif

    func body(content: Content) -> some View {
        content
            .onChange(of: value) { _, value in
                if !isFocused, draft.text != value { draft.text = value }
            }
            .onChange(of: isFocused) { _, isFocused in
                if !isFocused { save() }
            }
            .onDisappear(perform: save)
            #if os(iOS)
            // The app can be ended while it is in the background.
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { save() }
            }
            #endif
    }
}

/// A plan date (`YYYY-MM-DD`), or a button to add one.
struct PlanDateRow: View {
    let date: String?
    let set: (String?) -> Void

    var body: some View {
        if let day = date.flatMap(Self.day) {
            HStack(spacing: 8) {
                DatePicker("Date", selection: Binding(get: { day }, set: { set(Self.text($0)) }), displayedComponents: .date)
                Button("Remove Date", systemImage: "xmark.circle.fill") { set(nil) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.paneTertiary)
                    .help("Remove Date")
            }
        } else {
            LabeledContent("Date") {
                Button(date ?? "Add Date") { set(Self.text(Date())) }.rowButtonStyle()
            }
        }
    }

    /// Noon on that day here, so the picker shows the same calendar day in every time zone.
    static func day(_ text: String) -> Date? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        let day = DateComponents(calendar: Calendar(identifier: .gregorian), year: parts[0], month: parts[1], day: parts[2], hour: 12)
        return day.isValidDate ? day.date : nil
    }

    static func text(_ date: Date) -> String {
        let day = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", day.year ?? 1970, day.month ?? 1, day.day ?? 1)
    }
}

/// The steps an item belongs to: each opens or unlinks its step, and a menu links another.
struct PlanStepLinks: View {
    let document: PlanDocument
    let stepIDs: [String]
    let open: (String) -> Void
    let update: ([String]) -> Void

    var body: some View {
        let unlinked = document.activeSteps.filter { !stepIDs.contains($0.id) }
        LabeledContent("Steps") {
            HStack(spacing: 6) {
                ForEach(stepIDs.compactMap { document.step(id: $0) }) { step in
                    Menu(step.id) {
                        Text(step.title)
                        Button("Show Step \(step.id)", systemImage: "arrow.forward") { open(step.id) }
                            .disabled(step.archived)
                        Button("Unlink", systemImage: "minus.circle", role: .destructive) { update(stepIDs.filter { $0 != step.id }) }
                    }
                    .menuStyle(.button)
                    .buttonStyle(.bordered)
                    .menuIndicator(.hidden)
                    .controlSize(.small)
                    .fixedSize()
                    .help(step.title)
                    .accessibilityLabel("Step \(step.id), \(step.title)")
                }
                if !unlinked.isEmpty {
                    Menu("Link Step", systemImage: "plus") {
                        ForEach(unlinked) { step in
                            Button("\(step.id). \(step.title)") { update(stepIDs + [step.id]) }
                        }
                    }
                    .planIconMenu()
                }
            }
        }
    }
}

/// Archive and Delete for one item of the plan.
struct PlanItemMenu: View {
    let kind: String
    let archive: () -> Void
    let delete: () -> Void

    var body: some View {
        Menu("\(kind) Actions", systemImage: "ellipsis.circle") {
            Button("Archive \(kind)", systemImage: "archivebox", action: archive)
            Divider()
            Button("Delete \(kind)", systemImage: "trash", role: .destructive, action: delete)
        }
        .planIconMenu()
    }
}

/// Checks something off, which removes it from the list.
struct PlanCheckButton: View {
    let item: String
    let check: () -> Void

    var body: some View {
        #if os(iOS)
        Button("Check Off: \(item)", systemImage: "circle", action: check)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .imageScale(.large)
            .foregroundStyle(.paneSecondary)
        #else
        Toggle("Check Off: \(item)", isOn: Binding(get: { false }, set: { if $0 { check() } }))
            .labelsHidden()
            .toggleStyle(.checkbox)
            .help("Mark checked and remove (⌘Z to undo)")
        #endif
    }
}

struct PlanPill: View {
    let text: String
    let color: Color

    init(_ text: String, color: Color) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}

extension View {
    /// A menu shown as its icon, without a border or arrow.
    func planIconMenu() -> some View {
        labelStyle(.iconOnly)
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .fixedSize()
    }

    /// The grouped form the plan's sections and step details use, on the card's own background.
    func planForm() -> some View {
        formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            #if os(iOS)
            .scrollDismissesKeyboard(.interactively)
            #endif
    }

    /// Rows of a plan form or list, one step above the card in Dark Mode like Settings.
    @ViewBuilder func planRows() -> some View {
        #if os(iOS)
        listRowBackground(PaneColors.inputBackground)
        #else
        self
        #endif
    }
}

extension PlanStep.Status {
    var symbolName: String {
        switch self {
        case .done: "checkmark.circle.fill"
        case .started: "circle.lefthalf.filled"
        case .blocked: "exclamationmark.octagon.fill"
        case .deferred: "clock"
        case .todo: "circle"
        }
    }

    var tintColor: Color {
        switch self {
        case .done: .accentColor
        case .started: .blue
        case .blocked: .orange
        case .deferred, .todo: .secondary
        }
    }
}

extension PlanDecision.Status {
    var tintColor: Color {
        switch self {
        case .decided: .green
        case .proposed: .blue
        case .deferred: .secondary
        }
    }
}

extension PlanOptionalPatch {
    init(_ value: Value?) {
        self = value.map(PlanOptionalPatch.set) ?? .clear
    }
}
