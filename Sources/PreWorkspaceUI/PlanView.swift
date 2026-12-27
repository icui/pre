import EditorCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
private final class PlanViewState: ObservableObject {
    @Published var showsIntent = false
    @Published var isNarrow = false
}

/// The Plan entry on Mac and iPad: the goal and intent, agent proposals waiting for an answer,
/// and the plan's sections. Without a plan it offers to start one.
public struct PlanView: View {
    @ObservedObject var plan: PlanModel
    @StateObject private var state = PlanViewState()
    @FocusState private var isGoalFocused: Bool

    public init(plan: PlanModel) { self.plan = plan }

    public var body: some View {
        Group {
            if let document = plan.document {
                VStack(spacing: 0) {
                    header(document)
                    proposals
                    sectionPicker(document)
                    Divider()
                    section(document).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                PlanEmptyState(plan: plan)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onGeometryChange(for: Bool.self) { $0.size.width < 480 } action: { state.isNarrow = $0 }
        .accessibilityIdentifier("PrePlanView")
        .onChange(of: plan.goalFocusRequest) { isGoalFocused = true }
        #if os(iOS)
        .refreshable { plan.reloadAll() }
        #endif
    }

    // MARK: Header

    private func header(_ document: PlanDocument) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                PlanTextField(document.overview.goal, prompt: "Project goal", focus: $isGoalFocused) { goal in
                    let goal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !goal.isEmpty { plan.commit(.setGoal(goal)) }
                }
                .font(.title3.weight(.semibold))
                .accessibilityIdentifier("PlanGoalField")

                if plan.store?.canUndo == true {
                    Button(plan.undoTitle ?? "Undo", systemImage: "arrow.uturn.backward") { plan.undoFromButton() }
                        .modifier(HeaderIcon())
                }
                if plan.store?.canRedo == true {
                    Button(plan.redoTitle ?? "Redo", systemImage: "arrow.uturn.forward") { plan.redoFromButton() }
                        .modifier(HeaderIcon())
                }
                if state.isNarrow {
                    Button("Add Step", systemImage: "plus") { plan.perform(.addPlanStep) }
                        .modifier(HeaderIcon())
                } else {
                    Button("Add Step", systemImage: "plus") { plan.perform(.addPlanStep) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityIdentifier("PlanAddStepButton")
                }
                Menu("Plan Actions", systemImage: "ellipsis.circle") {
                    PlanCommandButtons(plan: plan, commands: [.archiveDonePlanSteps, .revisePlanInChat, .movePlanFolder, .archivePlan])
                    Divider()
                    PlanCommandButtons(plan: plan, commands: [.deletePlan])
                }
                .planIconMenu()
            }

            HStack(spacing: 8) {
                intentButton(document.overview.intent)
                Spacer(minLength: 8)
                if let location = plan.location {
                    Button("\(location.relativePath)/", systemImage: location.isCommitted ? "folder.badge.gearshape" : "folder") {
                        plan.perform(.movePlanFolder)
                    }
                    .buttonStyle(.plain)
                    .font(.caption.monospaced())
                    .foregroundStyle(.paneSecondary)
                    .lineLimit(1)
                    .help("Plan folder: \(location.relativePath)/ (\(location.kindLabel)). Click to move.")
                    .accessibilityLabel("Move plan folder, now \(location.relativePath)")
                    .accessibilityIdentifier("PlanLocationButton")
                }
            }

            if state.showsIntent {
                PlanTextEditor(document.overview.intent, prompt: "Describe product intent, constraints, or scope (Markdown supported)…", minLines: 3) {
                    plan.commit(.setIntent($0))
                }
                .padding(8)
                .paneInputSurface()
                .accessibilityIdentifier("PlanIntentEditor")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private struct HeaderIcon: ViewModifier {
        func body(content: Content) -> some View {
            content.labelStyle(.iconOnly).buttonStyle(.borderless)
        }
    }

    private func intentButton(_ intent: String) -> some View {
        let isEmpty = intent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Button {
            withAnimation(.easeInOut(duration: 0.15)) { state.showsIntent.toggle() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .rotationEffect(.degrees(state.showsIntent ? 90 : 0))
                Text(state.showsIntent ? "Intent" : isEmpty ? "Add intent…" : intent.replacingOccurrences(of: "\n", with: " "))
                    .lineLimit(1)
            }
            .font(.callout)
            .foregroundStyle(.paneSecondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(state.showsIntent ? "Hide Intent" : "Show Intent")
    }

    /// Proposals from every chat in this project.
    @ViewBuilder private var proposals: some View {
        let pending = plan.pendingProposals()
        if !pending.isEmpty {
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(pending) { PlanProposalCard(plan: plan, proposal: $0, showsSource: true) }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 260)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Sections

    private func sectionPicker(_ document: PlanDocument) -> some View {
        let picker = Picker("Plan Section", selection: $plan.section) {
            ForEach(PlanPaneSection.allCases) { section in
                Text(title(of: section, in: document)).tag(section)
            }
        }
        .labelsHidden()
        return ViewThatFits(in: .horizontal) {
            picker.pickerStyle(.segmented)
                #if os(macOS)
                .fixedSize()
                #endif
            picker.pickerStyle(.menu)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .accessibilityIdentifier("PlanSectionPicker")
    }

    private func title(of section: PlanPaneSection, in document: PlanDocument) -> String {
        let count = switch section {
        case .steps: document.activeSteps.count
        case .docs: document.activeDocs.count
        case .decisions: document.activeDecisions.count + document.activeOpenQuestions.count
        case .log: document.activeLogEntries.count
        case .archive: document.archivedSteps.count + document.archivedDocs.count + document.archivedDecisions.count
            + document.archivedOpenQuestions.count + document.archivedLogEntries.count
        }
        return count > 0 ? "\(section.title) (\(count))" : section.title
    }

    @ViewBuilder private func section(_ document: PlanDocument) -> some View {
        switch plan.section {
        case .steps: PlanSteps(plan: plan, document: document)
        case .docs: PlanDocs(plan: plan, document: document)
        case .decisions: PlanDecisions(plan: plan, document: document)
        case .log: PlanLog(plan: plan, document: document)
        case .archive: PlanArchive(plan: plan, document: document)
        }
    }
}

private struct PlanEmptyState: View {
    @ObservedObject var plan: PlanModel

    var body: some View {
        ScrollView {
            ContentUnavailableView {
                Label(plan.loadError == nil ? "No Project Plan" : "Couldn’t Load Plan", systemImage: SmartEntry.Kind.plan.symbolName)
            } description: {
                Text(plan.loadError ?? "Track your goal, prioritized steps, blockers, linked docs, decisions, and handoff log in this project.")
            } actions: {
                if plan.loadError != nil {
                    Button("Retry") { plan.reloadAll() }.buttonStyle(.borderedProminent)
                } else {
                    start
                }
            }
        }
        .defaultScrollAnchor(.center)
        .scrollBounceBehavior(.basedOnSize)
    }

    private var start: some View {
        VStack(spacing: 14) {
            TextField("Project goal (optional)", text: $plan.emptyGoalDraft)
                .paneTextField()
                .frame(maxWidth: 360)
                .onSubmit { plan.perform(.newPlan) }
                .accessibilityIdentifier("PlanEmptyGoalField")
            HStack(spacing: 10) {
                Button("New Plan") { plan.perform(.newPlan) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("PlanNewPlanButton")
                Button("Draft with Agent") { plan.perform(.draftPlanWithAgent) }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("PlanDraftWithAgentButton")
            }
            VStack(spacing: 4) {
                #if os(macOS)
                Text("Have existing Markdown notes? Choose Draft with Agent and attach them with +.")
                #endif
                if let location = plan.location, location.isCommitted {
                    Text("New plans will be created in \(location.relativePath)/.")
                }
            }
            .font(.caption)
            .foregroundStyle(.paneSecondary)
            .multilineTextAlignment(.center)
        }
    }
}

/// Menu items for plan commands, titled as in the menu bar.
public struct PlanCommandButtons: View {
    @ObservedObject var plan: PlanModel
    let commands: [EditorCommand]

    public init(plan: PlanModel, commands: [EditorCommand]) {
        self.plan = plan
        self.commands = commands
    }

    public var body: some View {
        ForEach(commands, id: \.self) { command in
            Button(command.descriptor.title, systemImage: command.planSymbolName,
                   role: command == .deletePlan || command == .deletePlanStep ? .destructive : nil) { plan.perform(command) }
                .disabled(!plan.commandContext.allows(command))
        }
    }
}

extension EditorCommand {
    /// The icon of a plan command in menus.
    var planSymbolName: String {
        switch self {
        case .newPlan: "plus.square"
        case .draftPlanWithAgent, .revisePlanInChat: "bubble.left.and.text.bubble.right"
        case .addPlanStep: "plus"
        case .movePlanStepUp: "arrow.up"
        case .movePlanStepDown: "arrow.down"
        case .markPlanStepTodo: PlanStep.Status.todo.symbolName
        case .markPlanStepStarted: PlanStep.Status.started.symbolName
        case .markPlanStepBlocked: PlanStep.Status.blocked.symbolName
        case .markPlanStepDone: PlanStep.Status.done.symbolName
        case .markPlanStepDeferred: PlanStep.Status.deferred.symbolName
        case .startPlanStepInChat: "bubble.left"
        case .archiveDonePlanSteps, .archivePlan: "archivebox"
        case .addPlanDoc: PlanPaneSection.docs.symbolName
        case .addPlanDecision: PlanPaneSection.decisions.symbolName
        case .addPlanQuestion: "questionmark.circle"
        case .addPlanLogEntry: PlanPaneSection.log.symbolName
        case .movePlanFolder: "folder"
        case .deletePlan, .deletePlanStep: "trash"
        default: SmartEntry.Kind.plan.symbolName
        }
    }
}

/// The plan's alerts and file pickers. Place one in each window, behind everything: plan commands
/// also run from menus while the plan isn't shown.
public struct PlanDialogs: View {
    @ObservedObject var plan: PlanModel

    public init(plan: PlanModel) { self.plan = plan }

    public var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .alert(plan.alert?.title ?? "", isPresented: isSet(\.alert), presenting: plan.alert) { _ in
                Button("OK", role: .cancel) {}
            } message: { Text($0.message) }
            .alert("Delete the Project Plan?", isPresented: $plan.isConfirmingDelete) {
                Button("Delete", role: .destructive) { plan.delete() }
                Button("Cancel", role: .cancel) {}
            } message: { Text(plan.deleteMessage) }
            .background { moving }
            .background { picker }
    }

    private var moving: some View {
        Color.clear.alert("Move Project Plan", isPresented: $plan.isMoving) {
            TextField("docs/plan", text: $plan.moveDestination)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
            Button("Move") { plan.move(to: plan.moveDestination) }
            // The picker can only open once this alert is gone.
            Button("Choose Folder…") { Task { plan.filePicker = .destination } }
            Button("Cancel", role: .cancel) {}
        } message: { Text(plan.moveMessage) }
    }

    private var picker: some View {
        let kind = plan.filePicker
        return Color.clear
            .fileImporter(isPresented: isSet(\.filePicker), allowedContentTypes: kind == .destination ? [.folder] : [.item]) { result in
                guard let kind, case .success(let url) = result else { return }
                plan.picked(url, for: kind)
            }
            .fileDialogDefaultDirectory(plan.host?.planWorkspace)
            .fileDialogConfirmationLabel(kind == .destination ? "Move Here" : "Link")
    }

    private func isSet<Value>(_ path: ReferenceWritableKeyPath<PlanModel, Value?>) -> Binding<Bool> {
        Binding(get: { plan[keyPath: path] != nil }, set: { if !$0 { plan[keyPath: path] = nil } })
    }
}
