import EditorCore
import SwiftUI

@MainActor
private final class PlanNewItem: ObservableObject {
    @Published var text = ""

    var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// One line to type a new item in, with Add beside it.
private struct PlanAddRow: View {
    let prompt: String
    /// False keeps the text, to correct it.
    let add: (String) -> Bool
    @StateObject private var item = PlanNewItem()

    var body: some View {
        HStack {
            TextField(prompt, text: $item.text, prompt: Text(prompt).foregroundStyle(PaneColors.placeholder))
                .labelsHidden()
                .textFieldStyle(.plain)
                .onSubmit(submit)
            Button("Add", action: submit)
                .rowButtonStyle()
                .disabled(item.trimmed.isEmpty)
        }
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }

    private func submit() {
        if !item.trimmed.isEmpty, add(item.trimmed) { item.text = "" }
    }
}

/// A section heading with a button that adds to it.
private struct PlanSectionHeader: View {
    let title: String
    let button: String
    let add: () -> Void

    var body: some View {
        HStack {
            Text(title).font(.headline)
            Spacer()
            Button(button, systemImage: "plus", action: add)
                .buttonStyle(.borderless)
                .font(.callout)
        }
        .textCase(nil)
    }
}

private extension PlanModel {
    func showStep(_ id: String) {
        selectedStepID = id
        isDetailOpen = true
        section = .steps
    }
}

// MARK: Docs

struct PlanDocs: View {
    @ObservedObject var plan: PlanModel
    let document: PlanDocument

    var body: some View {
        Form {
            Section {
                PlanAddRow(prompt: "Path in this project, such as DESIGN.md") { plan.addDoc(path: $0) }
                    .accessibilityIdentifier("PlanDocPathInput")
                Button("Choose File…", systemImage: "folder") { plan.perform(.addPlanDoc) }
                    .rowButtonStyle()
                    .accessibilityIdentifier("PlanDocChooseFileButton")
            } footer: {
                if document.activeDocs.isEmpty {
                    Text("Link specs like DESIGN.md to open them from here and refer to them from steps.")
                }
            }
            .planRows()
            ForEach(document.activeDocs) { doc in
                Section { rows(doc) }.planRows()
            }
        }
        .planForm()
    }

    @ViewBuilder private func rows(_ doc: PlanDoc) -> some View {
        let exists = plan.exists(doc)
        HStack(spacing: 8) {
            Button { plan.open(doc) } label: {
                Label(doc.displayTitle, systemImage: "doc.text").font(.headline)
            }
            .buttonStyle(.borderless)
            .disabled(!exists)
            .accessibilityIdentifier("PlanDocOpen-\(doc.id)")
            if !exists { PlanPill("Missing", color: .orange) }
            Spacer()
            PlanItemMenu(kind: "Doc") {
                plan.apply(.setDocArchived(id: doc.id, archived: true), resignFocus: true)
            } delete: {
                plan.apply(.deleteDoc(id: doc.id), resignFocus: true)
            }
        }
        LabeledContent("Path") {
            PlanTextField(doc.path, prompt: "Path in this project", alignment: .trailing) { path in
                let path = path.trimmingCharacters(in: .whitespacesAndNewlines)
                if !path.isEmpty { plan.commit(.updateDoc(id: doc.id, path: path)) }
            }
            .font(.callout.monospaced())
        }
        LabeledContent("Title") {
            PlanTextField(doc.title ?? "", prompt: "Optional", alignment: .trailing) { title in
                let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
                plan.commit(.updateDoc(id: doc.id, title: PlanOptionalPatch(title.isEmpty ? nil : title)))
            }
        }
        PlanTextEditor(doc.note, prompt: "Note about this document…", minLines: 1) { plan.commit(.updateDoc(id: doc.id, note: $0)) }
        PlanStepLinks(document: document, stepIDs: doc.stepIDs, open: plan.showStep) {
            plan.apply(.updateDoc(id: doc.id, stepIDs: $0), resignFocus: true)
        }
    }
}

// MARK: Decisions and open questions

struct PlanDecisions: View {
    @ObservedObject var plan: PlanModel
    let document: PlanDocument

    var body: some View {
        Form {
            Section {
                if document.activeDecisions.isEmpty { Text("No decisions recorded yet.").foregroundStyle(.paneSecondary) }
            } header: {
                PlanSectionHeader(title: "Decisions", button: "Add Decision") { plan.perform(.addPlanDecision) }
            }
            .planRows()
            ForEach(document.activeDecisions) { decision in
                Section { rows(decision) }.planRows()
            }
            Section {
                if document.activeOpenQuestions.isEmpty { Text("No open questions.").foregroundStyle(.paneSecondary) }
            } header: {
                PlanSectionHeader(title: "Open Questions", button: "Add Question") { plan.perform(.addPlanQuestion) }
            }
            .planRows()
            ForEach(document.activeOpenQuestions) { question in
                Section { rows(question) }.planRows()
            }
        }
        .planForm()
    }

    @ViewBuilder private func rows(_ decision: PlanDecision) -> some View {
        HStack(spacing: 8) {
            PlanTextField(decision.title, prompt: "Decision title") { title in
                let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty { plan.commit(.updateDecision(id: decision.id, title: title)) }
            }
            .font(.headline)
            PlanItemMenu(kind: "Decision") {
                plan.apply(.setDecisionArchived(id: decision.id, archived: true), resignFocus: true)
            } delete: {
                plan.apply(.deleteDecision(id: decision.id), resignFocus: true)
            }
        }
        PlanTextEditor(decision.body, prompt: "Rationale, trade-offs, and consequences…") {
            plan.commit(.updateDecision(id: decision.id, body: $0))
        }
        Picker("Status", selection: Binding(
            get: { decision.status },
            set: { if $0 != decision.status { plan.apply(.updateDecision(id: decision.id, status: $0), resignFocus: true) } }
        )) {
            ForEach(PlanDecision.Status.allCases, id: \.self) { Text($0.displayName).tag($0) }
        }
        .pickerStyle(.menu)
        PlanDateRow(date: decision.date) {
            plan.apply(.updateDecision(id: decision.id, date: PlanOptionalPatch($0)), resignFocus: true)
        }
        PlanStepLinks(document: document, stepIDs: decision.stepIDs, open: plan.showStep) {
            plan.apply(.updateDecision(id: decision.id, stepIDs: $0), resignFocus: true)
        }
    }

    @ViewBuilder private func rows(_ question: PlanOpenQuestion) -> some View {
        HStack(spacing: 8) {
            PlanTextField(question.question, prompt: "Open question") { text in
                let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { plan.commit(.updateOpenQuestion(id: question.id, question: text)) }
            }
            .font(.headline)
            PlanItemMenu(kind: "Question") {
                plan.apply(.setOpenQuestionArchived(id: question.id, archived: true), resignFocus: true)
            } delete: {
                plan.apply(.deleteOpenQuestion(id: question.id), resignFocus: true)
            }
        }
        PlanTextEditor(question.notes, prompt: "Options or context…") { plan.commit(.updateOpenQuestion(id: question.id, notes: $0)) }
        PlanStepLinks(document: document, stepIDs: question.stepIDs, open: plan.showStep) {
            plan.apply(.updateOpenQuestion(id: question.id, stepIDs: $0), resignFocus: true)
        }
    }
}

// MARK: Current state and log

struct PlanLog: View {
    @ObservedObject var plan: PlanModel
    let document: PlanDocument

    var body: some View {
        let state = document.currentState
        Form {
            Section("Current State") {
                PlanTextEditor(state.summary, prompt: "Where the project stands right now…") { plan.commit(.setCurrentState(summary: $0)) }
            }
            .planRows()
            Section {
                PlanTextEditor(state.next, prompt: "Next concrete action to pick up…", minLines: 1) { plan.commit(.setCurrentState(next: $0)) }
                if !state.next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("Mark Done", systemImage: "checkmark") { plan.clearNext() }
                        .rowButtonStyle()
                }
            } header: { Text("Next") }
            .planRows()
            Section("Needs Your Check") {
                ForEach(Array(state.needsHumanCheck.enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        PlanCheckButton(item: item) { plan.completeHumanCheck(at: index) }
                        PlanTextField(item, prompt: "Item to check") { setCheck($0, at: index) }
                    }
                }
                PlanAddRow(prompt: "Add something to check…") {
                    plan.apply(.setCurrentState(needsHumanCheck: state.needsHumanCheck + [$0]))
                }
            }
            .planRows()
            Section {
                if document.activeLogEntries.isEmpty { Text("No handoff log entries yet.").foregroundStyle(.paneSecondary) }
            } header: {
                PlanSectionHeader(title: "Handoff Log", button: "Add Log Entry") { plan.perform(.addPlanLogEntry) }
            }
            .planRows()
            ForEach(document.activeLogEntries) { entry in
                Section { rows(entry) }.planRows()
            }
        }
        .planForm()
    }

    private func setCheck(_ text: String, at index: Int) {
        guard var checks = plan.document?.currentState.needsHumanCheck, checks.indices.contains(index) else { return }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { checks.remove(at: index) } else { checks[index] = text }
        plan.commit(.setCurrentState(needsHumanCheck: checks))
    }

    @ViewBuilder private func rows(_ entry: PlanLogEntry) -> some View {
        HStack(spacing: 8) {
            PlanTextField(entry.title, prompt: "Log entry title") { title in
                let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty { plan.commit(.updateLogEntry(id: entry.id, title: title)) }
            }
            .font(.headline)
            PlanItemMenu(kind: "Entry") {
                plan.apply(.setLogEntryArchived(id: entry.id, archived: true), resignFocus: true)
            } delete: {
                plan.apply(.deleteLogEntry(id: entry.id), resignFocus: true)
            }
        }
        PlanTextEditor(entry.body, prompt: "What changed, how it was verified, and any notes…") {
            plan.commit(.updateLogEntry(id: entry.id, body: $0))
        }
        PlanDateRow(date: entry.date) {
            plan.apply(.updateLogEntry(id: entry.id, date: PlanOptionalPatch($0)), resignFocus: true)
        }
        PlanStepLinks(document: document, stepIDs: entry.stepIDs, open: plan.showStep) {
            plan.apply(.updateLogEntry(id: entry.id, stepIDs: $0), resignFocus: true)
        }
    }
}

// MARK: Archive

struct PlanArchive: View {
    @ObservedObject var plan: PlanModel
    let document: PlanDocument

    var body: some View {
        if document.archivedSteps.isEmpty, document.archivedDocs.isEmpty, document.archivedDecisions.isEmpty,
           document.archivedOpenQuestions.isEmpty, document.archivedLogEntries.isEmpty {
            ContentUnavailableView("Archive Is Empty", systemImage: "archivebox",
                description: Text("Archived steps, docs, decisions, questions, and log entries appear here and can be restored anytime."))
        } else {
            Form {
                group("Steps", document.archivedSteps) { step in
                    row("\(step.id). \(step.title)", step.status.displayName,
                        restore: .setStepArchived(id: step.id, archived: false), delete: .deleteStep(id: step.id))
                }
                group("Docs", document.archivedDocs) { doc in
                    row(doc.displayTitle, doc.path, restore: .setDocArchived(id: doc.id, archived: false), delete: .deleteDoc(id: doc.id))
                }
                group("Decisions", document.archivedDecisions) { decision in
                    row(decision.title, decision.status.displayName,
                        restore: .setDecisionArchived(id: decision.id, archived: false), delete: .deleteDecision(id: decision.id))
                }
                group("Open Questions", document.archivedOpenQuestions) { question in
                    row(question.question, nil,
                        restore: .setOpenQuestionArchived(id: question.id, archived: false), delete: .deleteOpenQuestion(id: question.id))
                }
                group("Log Entries", document.archivedLogEntries) { entry in
                    row(entry.title, entry.date,
                        restore: .setLogEntryArchived(id: entry.id, archived: false), delete: .deleteLogEntry(id: entry.id))
                }
            }
            .planForm()
        }
    }

    @ViewBuilder private func group<Item: Identifiable>(_ title: String, _ items: [Item],
                                                        @ViewBuilder row: @escaping (Item) -> some View) -> some View {
        if !items.isEmpty {
            Section(title) { ForEach(items, content: row) }.planRows()
        }
    }

    private func row(_ title: String, _ detail: String?, restore: PlanOperation, delete: PlanOperation) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail, !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.paneSecondary) }
            }
            Spacer()
            Button("Restore") { plan.apply(restore, resignFocus: true) }
                .rowButtonStyle()
            Button("Delete", systemImage: "trash", role: .destructive) { plan.apply(delete, resignFocus: true) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Delete")
        }
    }
}
