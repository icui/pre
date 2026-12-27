import EditorCore
import SwiftUI

/// One step in its own popup or pane, with buttons to the steps before and after it.
public struct PlanStepEntryView: View {
    @ObservedObject var plan: PlanModel
    let stepID: String

    public init(plan: PlanModel, stepID: String) {
        self.plan = plan
        self.stepID = stepID
    }

    public var body: some View {
        if let document = plan.document, let step = plan.activeStep(stepID) {
            PlanStepDetail(plan: plan, document: document, step: step, entryID: SmartEntry.planStepID(stepID))
                .id(stepID)
        } else {
            ContentUnavailableView {
                Label("Step Not Available", systemImage: SmartEntry.Kind.plan.symbolName)
            } description: {
                Text("Step \(stepID) was removed or archived.")
            } actions: {
                Button("Open Plan") { plan.perform(.showPlan) }.buttonStyle(.borderedProminent)
            }
        }
    }
}

/// Everything about one step, edited in place.
struct PlanStepDetail: View {
    @ObservedObject private var models = AgentModelStore.shared
    @ObservedObject var plan: PlanModel
    let document: PlanDocument
    let step: PlanStep
    /// Set in the step's own popup or pane, which then goes to other steps in place.
    var entryID: SmartEntry.ID?
    var back: (() -> Void)?
    var openAsPopup: (() -> Void)?
    var close: (() -> Void)?
    @FocusState private var isTitleFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            bar
            Form {
                overview
                text("Instruction", step.instruction, prompt: "What needs to be done in this step…", minLines: 4) {
                    .updateStep(id: step.id, instruction: $0)
                }
                text("Completion Check", step.completionCheck, prompt: "How to verify this step is done…") {
                    .updateStep(id: step.id, completionCheck: $0)
                }
                text("Notes", step.notes, prompt: "Additional notes or context…") { .updateStep(id: step.id, notes: $0) }
                blockers
                docs
                related
            }
            .planForm()
        }
        .onAppear {
            guard plan.stepIDToFocus == step.id else { return }
            plan.stepIDToFocus = nil
            DispatchQueue.main.async { isTitleFocused = true }
        }
        .accessibilityIdentifier("PlanStepDetail-\(step.id)")
    }

    // MARK: Bar

    private var bar: some View {
        HStack(spacing: 12) {
            if let back {
                Button("Steps", systemImage: "chevron.backward", action: back)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("PlanStepBackButton")
            } else {
                Text("Step \(step.id)")
                    .font(.callout.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.paneSecondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            if let entryID { neighbors(entryID) }
            Spacer(minLength: 4)
            if step.status != .done { startInChat }
            if let openAsPopup {
                icon("Open as Popup", "macwindow.on.rectangle", action: openAsPopup)
                    .accessibilityIdentifier("PlanStepOpenAsPopupButton")
            }
            Menu("Step Actions", systemImage: "ellipsis.circle") {
                PlanStepOrderButtons(plan: plan, document: document, step: step)
            }
            .planIconMenu()
            if let close {
                icon("Close Detail", "xmark", action: close).accessibilityIdentifier("PlanStepCloseDetailButton")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private func icon(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: symbol, action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help(title)
    }

    private func neighbors(_ entryID: SmartEntry.ID) -> some View {
        let ids = PlanDocument.StepGroup.allCases.flatMap { document.steps(in: $0) }.map(\.id)
        let index = ids.firstIndex(of: step.id) ?? 0
        return HStack(spacing: 8) {
            icon("Previous Step", "chevron.up") { plan.show(ids[index - 1], replacing: entryID) }
                .disabled(index == 0)
                .accessibilityIdentifier("PlanStepPreviousButton")
            icon("Next Step", "chevron.down") { plan.show(ids[index + 1], replacing: entryID) }
                .disabled(index + 1 >= ids.count)
                .accessibilityIdentifier("PlanStepNextButton")
        }
    }

    /// Starts with the default agent; the menu chooses another agent and model.
    private var startInChat: some View {
        Menu("Start in Chat", systemImage: "bubble.left.and.text.bubble.right") {
            ForEach([ChatProvider.claude, .codex, .antigravity], id: \.self) { provider in
                let choices = models.models(for: provider, scope: plan.host?.planModelScope ?? .local).filter { models.shows($0, for: provider) }
                if !choices.isEmpty {
                    Section(provider.shortName) {
                        ForEach(choices) { model in
                            Button(model.displayName) { plan.startInChat(step.id, provider: provider, model: model.value) }
                        }
                    }
                }
            }
        } primaryAction: {
            plan.startInChat(step.id)
        }
        .menuStyle(.button)
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .fixedSize()
        .task { await plan.host?.refreshPlanModels() }
        .accessibilityIdentifier("PlanStartInChatButton")
    }

    // MARK: Fields

    private var overview: some View {
        Section {
            PlanTextField(step.title, prompt: "Step title", focus: $isTitleFocused) { title in
                let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty { plan.commit(.updateStep(id: step.id, title: title)) }
            }
            .font(.title3.weight(.semibold))
            .accessibilityIdentifier("PlanStepTitleField")
            Picker("Status", selection: Binding(
                get: { step.status },
                set: { if $0 != step.status { plan.setStatus($0, of: step.id) } }
            )) {
                ForEach(PlanStep.Status.allCases, id: \.self) { Label($0.displayName, systemImage: $0.symbolName).tag($0) }
            } currentValueLabel: {
                Text("\(Image(systemName: step.status.symbolName)) \(step.status.displayName)")
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("PlanStepStatusMenu")
            Picker("Priority", selection: Binding(
                get: { step.priority },
                set: { if $0 != step.priority { plan.apply(.updateStep(id: step.id, priority: $0), resignFocus: true) } }
            )) {
                ForEach(PlanStep.Priority.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("PlanStepPriorityPicker")
        }
        .planRows()
    }

    private func text(_ title: String, _ value: String, prompt: String, minLines: Int = 2,
                      _ operation: @escaping (String) -> PlanOperation) -> some View {
        Section(title) {
            PlanTextEditor(value, prompt: prompt, minLines: minLines) { plan.commit(operation($0)) }
        }
        .planRows()
    }

    private func go(to stepID: String) {
        if let entryID {
            plan.show(stepID, replacing: entryID)
        } else {
            plan.selectedStepID = stepID
        }
    }

    private var blockers: some View {
        let eligible = PlanStepOrdering.eligibleBlockers(forStep: step.id, in: document)
        let blocked = document.blockedSteps(byStep: step.id)
        return Section {
            ForEach(document.blockingSteps(forStep: step.id)) { blocker in
                linkRow("\(blocker.id). \(blocker.title)", systemImage: blocker.status.symbolName, tint: blocker.status.tintColor,
                        remove: "Remove Blocker") { go(to: blocker.id) } unlink: {
                    plan.apply(.unlinkStepBlocker(stepID: step.id, blockerStepID: blocker.id), resignFocus: true)
                }
            }
            PlanTextField(step.blockerNote, prompt: "Blocker note (optional)") { plan.commit(.updateStep(id: step.id, blockerNote: $0)) }
            if !blocked.isEmpty {
                LabeledContent("Blocks") {
                    HStack(spacing: 6) {
                        ForEach(blocked) { other in
                            Button(other.id) { go(to: other.id) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .help(other.title)
                                .accessibilityLabel("Step \(other.id), \(other.title)")
                        }
                    }
                }
            }
        } header: {
            HStack {
                Text("Blockers")
                Spacer()
                Menu("Add Blocker", systemImage: "plus") {
                    ForEach(eligible) { other in
                        Button("\(other.id). \(other.title)") {
                            plan.apply(.linkStepBlocker(stepID: step.id, blockerStepID: other.id), resignFocus: true)
                        }
                    }
                }
                .planIconMenu()
                .disabled(eligible.isEmpty)
                .help("Add Blocker")
                .accessibilityIdentifier("PlanStepAddBlockerMenu")
            }
        }
        .planRows()
    }

    private var docs: some View {
        let linked = document.docs(forStep: step.id)
        let others = document.activeDocs.filter { !$0.stepIDs.contains(step.id) }
        return Section {
            if linked.isEmpty { Text("No linked docs.").foregroundStyle(.paneSecondary) }
            ForEach(linked) { doc in
                linkRow(doc.displayTitle, detail: doc.path, systemImage: "doc.text", tint: .paneSecondary,
                        remove: "Unlink Doc") { plan.open(doc) } unlink: { plan.toggle(doc, linkedToStep: step.id) }
            }
        } header: {
            HStack {
                Text("Linked Docs")
                Spacer()
                Menu("Link Doc", systemImage: "plus") {
                    ForEach(others) { doc in
                        Button("\(doc.displayTitle) (\(doc.path))") { plan.toggle(doc, linkedToStep: step.id) }
                    }
                    Divider()
                    Button("Choose File…", systemImage: "folder") { plan.chooseDoc(linkedStepID: step.id) }
                }
                .planIconMenu()
                .help("Link Doc")
                .accessibilityIdentifier("PlanStepLinkDocMenu")
            }
        }
        .planRows()
    }

    private func linkRow(_ title: String, detail: String? = nil, systemImage: String, tint: Color, remove: String,
                         open: @escaping () -> Void, unlink: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Button(action: open) {
                HStack(spacing: 8) {
                    Image(systemName: systemImage).foregroundStyle(tint)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).lineLimit(2)
                        if let detail, detail != title {
                            Text(detail).font(.caption.monospaced()).foregroundStyle(.paneSecondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            icon(remove, "minus.circle", action: unlink).foregroundStyle(.paneSecondary)
        }
    }

    // MARK: Related

    @ViewBuilder private var related: some View {
        let decisions = document.decisions(forStep: step.id)
        let questions = document.openQuestions(forStep: step.id)
        let entries = document.logEntries(forStep: step.id)
        let chats = plan.chats(forStep: step.id)
        Section {
            ForEach(chats) { chat in
                relatedRow(chat.title, SmartEntry.Kind.chat.symbolName, detail: chat.isPast ? "Past" : nil) {
                    plan.host?.openPlanChat(chat.id, placement: .forClick)
                }
            }
            ForEach(decisions) { decision in
                relatedRow(decision.title, PlanPaneSection.decisions.symbolName, detail: decision.status.displayName) { show(.decisions) }
            }
            ForEach(questions) { question in
                relatedRow(question.question, "questionmark.circle", detail: nil) { show(.decisions) }
            }
            ForEach(entries) { entry in
                relatedRow(entry.title, PlanPaneSection.log.symbolName, detail: entry.date) { show(.log) }
            }
        } header: {
            if !decisions.isEmpty || !questions.isEmpty || !entries.isEmpty || !chats.isEmpty { Text("Related") }
        } footer: {
            Text("Updated \(step.updatedAt.formatted(date: .abbreviated, time: .shortened)) by \(step.updatedBy == .human ? "you" : step.updatedBy.displayName)")
        }
        .planRows()
    }

    private func show(_ section: PlanPaneSection) {
        plan.section = section
        if entryID != nil { plan.host?.returnToPlan() }
    }

    private func relatedRow(_ title: String, _ symbol: String, detail: String?, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: symbol).foregroundStyle(.paneSecondary)
                Text(title).lineLimit(2)
                Spacer(minLength: 8)
                if let detail { Text(detail).font(.callout).foregroundStyle(.paneSecondary) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
