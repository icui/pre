import AppKit
import EditorCore
import SwiftUI

/// The structured project plan (PLAN step 19f): stored as one JSON file per item in the main
/// checkout's `.pre/plan/`, updated through typed `PlanOperation`s with in-memory undo, and
/// watched for outside edits. Full in-place Plan pane editing arrives in step 19g.
extension WorkspaceWindowModel {
    /// Ensures `planStore` and `planWatcher` point at the resolved plan directory for `mainFolder`
    /// (the main Git checkout's `.pre/plan/` for both main checkouts and linked worktrees).
    func syncPlanStoreLocation() {
        guard let mainFolder else {
            planWatcher?.stop()
            planWatcher = nil
            planStore = nil
            clearPlanState()
            return
        }
        let targetDir = PlanLocation.defaultPlanDirectory(for: mainFolder)
        if let store = planStore, store.planDirectory == targetDir {
            store.keepOutOfGit = keepsDotPreOutOfGit
            return
        }
        planWatcher?.stop()
        let store = PlanStore(workspace: mainFolder, keepOutOfGit: keepsDotPreOutOfGit)
        planStore = store
        planWatcher = PlanFolderWatcher(planDirectory: store.planDirectory) { [weak self] in
            self?.reloadPlan()
        }
    }

    /// Reads the plan folder from disk. When it's gone, removes the Plan entry and pane.
    func reloadPlan() {
        syncPlanStoreLocation()
        guard let store = planStore else { return }
        do {
            _ = try store.reload()
            planLoadError = nil
        } catch {
            planLoadError = error.localizedDescription
            return
        }
        let loaded = store.document
        guard loaded != projectPlan else { return }
        if let loaded {
            projectPlan = loaded
        } else {
            clearPlanState()
        }
    }

    private func clearPlanState() {
        guard projectPlan != nil else { return }
        var area = self.area
        area.remove(SmartEntry.planID)
        withAnimation(Motion.layout) {
            self.area = area
            projectPlan = nil
        }
        syncSelection()
    }

    func planEntry(_ plan: PlanDocument) -> SmartEntry {
        .plan(nextStep: plan.nextStep?.title)
    }

    @discardableResult
    func createPlan(goal: String, intent: String = "") -> Bool {
        syncPlanStoreLocation()
        guard let store = planStore else { return false }
        do {
            let created = try store.createPlan(goal: goal, intent: intent, actor: .human)
            planLoadError = nil
            withAnimation(Motion.layout) { projectPlan = created }
            sidebarClose.unhide(SmartEntry.planID)
            return true
        } catch {
            presentPlanError(error, title: "Couldn’t Create the Plan")
            return false
        }
    }

    @discardableResult
    func applyPlanOperation(_ operation: PlanOperation, actor: PlanActor = .human) -> PlanMutation? {
        syncPlanStoreLocation()
        guard let store = planStore else { return nil }
        do {
            let mutation = try store.apply(operation, actor: actor)
            planLoadError = nil
            if mutation.didChange {
                withAnimation(Motion.layout) { projectPlan = store.document }
                sidebarClose.unhide(SmartEntry.planID)
            }
            return mutation
        } catch {
            presentPlanError(error, title: "Couldn’t Update the Plan")
            return nil
        }
    }

    func undoPlan() {
        guard let store = planStore, store.canUndo else { return }
        do {
            if try store.undo() != nil {
                withAnimation(Motion.layout) { projectPlan = store.document }
            }
        } catch {
            presentPlanError(error, title: "Couldn’t Undo Plan Change")
        }
    }

    func redoPlan() {
        guard let store = planStore, store.canRedo else { return }
        do {
            if try store.redo() != nil {
                withAnimation(Motion.layout) { projectPlan = store.document }
            }
        } catch {
            presentPlanError(error, title: "Couldn’t Redo Plan Change")
        }
    }

    func setPlanStepStatus(_ stepID: String, status: PlanStep.Status) {
        _ = applyPlanOperation(.setStepStatus(id: stepID, status: status))
    }

    /// Start in Chat: marks the step started if still todo and opens a chat linked to `stepID`
    /// with the step's scoped delegation prompt in the composer, ready to send.
    func startPlanStep(_ stepID: String) {
        guard let plan = projectPlan, let step = plan.step(id: stepID) else { return }
        if step.status == .todo {
            setPlanStepStatus(stepID, status: .started)
        }
        guard let prompt = (projectPlan ?? plan).delegationPrompt(forStepID: stepID) else { return }
        newChat(prompt: prompt, attachments: [], stepID: stepID)
    }

    /// Revise in Chat: a read-only chat with the `plan` skill and the current plan summary attached.
    func revisePlanInChat() {
        guard let plan = projectPlan else { return }
        let attachment = ChatAttachment(kind: .pane, title: "Plan", text: plan.summaryText)
        newChat(attachments: [attachment], permission: .readOnly, skills: ["plan"])
    }

    /// Opens a linked workspace-relative Markdown doc in a regular editor pane.
    func openPlanDoc(_ doc: PlanDoc) {
        guard let mainFolder else { return }
        let url = mainFolder.appending(path: doc.path, directoryHint: .notDirectory)
        openFile(url, relativeTo: mainFolder)
    }

    /// Delete Plan: removes the plan folder after asking; the Plan entry and its pane go.
    func confirmDeletePlan() {
        guard let store = planStore, let plan = projectPlan else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete the project plan?"
        alert.informativeText = "“\(plan.overview.goal)” and its \(plan.steps.count) steps will be removed from \(store.planDirectory.lastPathComponent)/. Chats about it stay."
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        let delete = { [weak self] in
            guard let self, let store = self.planStore else { return }
            do {
                try store.deletePlan()
            } catch {
                self.presentPlanError(error, title: "Couldn’t Delete the Plan")
                return
            }
            self.clearPlanState()
        }
        if let window {
            alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { delete() } }
        } else if alert.runModal() == .alertFirstButtonReturn {
            delete()
        }
    }

    func showPlan() {
        guard let projectPlan else { return }
        open(planEntry(projectPlan))
    }

    private func presentPlanError(_ error: Error, title: String) {
        let alert = NSAlert(error: error)
        alert.messageText = title
        alert.runModal()
    }
}

/// The Plan entry's view (step 19f store view; step 19g adds full in-place editing, drag reorder,
/// persistent empty state, and command routing).
struct PlanView: View {
    @ObservedObject var window: WorkspaceWindowModel

    var body: some View {
        if let plan = window.projectPlan {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Goal").font(.caption).foregroundStyle(.paneSecondary)
                        Text(plan.overview.goal).font(.title3.weight(.semibold)).textSelection(.enabled)
                        if !plan.overview.intent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(plan.overview.intent)
                                .font(.callout)
                                .foregroundStyle(.paneSecondary)
                                .textSelection(.enabled)
                        }
                    }

                    if !plan.currentState.next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || !plan.currentState.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Current State").font(.caption).foregroundStyle(.paneSecondary)
                            if !plan.currentState.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text(plan.currentState.summary).font(.callout).textSelection(.enabled)
                            }
                            if !plan.currentState.next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text("Next: \(plan.currentState.next)")
                                    .font(.callout.weight(.medium))
                                    .textSelection(.enabled)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Steps").font(.caption).foregroundStyle(.paneSecondary)
                        if plan.activeSteps.isEmpty {
                            Text("No active steps.").foregroundStyle(.paneSecondary)
                        }
                        ForEach(plan.activeSteps) { step in
                            stepRow(step, isNext: step.id == plan.nextStep?.id)
                        }
                    }

                    if !plan.activeDocs.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Docs").font(.caption).foregroundStyle(.paneSecondary)
                            ForEach(plan.activeDocs) { doc in
                                HStack {
                                    Button(doc.displayTitle) { window.openPlanDoc(doc) }
                                    Text(doc.path).font(.caption).foregroundStyle(.paneSecondary)
                                    Spacer()
                                }
                            }
                        }
                    }

                    if !plan.activeDecisions.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Decisions").font(.caption).foregroundStyle(.paneSecondary)
                            ForEach(plan.activeDecisions) { decision in
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(decision.title).fontWeight(.medium)
                                        Text(decision.status.displayName).font(.caption).foregroundStyle(.paneSecondary)
                                    }
                                    if !decision.body.isEmpty {
                                        Text(decision.body).font(.callout).foregroundStyle(.paneSecondary)
                                    }
                                }
                                .textSelection(.enabled)
                            }
                        }
                    }

                    HStack {
                        Button("Revise in Chat") { window.revisePlanInChat() }
                        if window.planStore?.canUndo == true {
                            Button("Undo") { window.undoPlan() }
                        }
                        Spacer()
                        Button("Delete Plan…", role: .destructive) { window.confirmDeletePlan() }
                    }
                }
                .padding(20)
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("PrePlanView")
        } else {
            ContentUnavailableView {
                Label("No Plan", systemImage: SmartEntry.Kind.plan.symbolName)
            } description: {
                Text(window.planLoadError ?? "No structured plan exists in this workspace yet.")
            }
        }
    }

    private func stepRow(_ step: PlanStep, isNext: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button {
                window.setPlanStepStatus(step.id, status: step.status == .done ? .todo : .done)
            } label: {
                Image(systemName: stepSymbol(step.status))
                    .foregroundStyle(step.status == .done ? AnyShapeStyle(.tint) : AnyShapeStyle(.paneSecondary))
            }
            .buttonStyle(.plain)
            .help(step.status == .done ? "Mark as To Do" : "Mark as Done")
            .accessibilityLabel(step.status == .done ? "Mark step \(step.id) as to do" : "Mark step \(step.id) as done")

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("\(step.id). \(step.title)")
                        .fontWeight(isNext ? .semibold : .regular)
                        .strikethrough(step.status == .done)
                    if isNext { Text("Next").font(.caption).foregroundStyle(.tint) }
                    if step.status != .todo && step.status != .done {
                        Text(step.status.displayName).font(.caption).foregroundStyle(.paneSecondary)
                    }
                }
                if !step.completionCheck.isEmpty {
                    Text("Done when: " + step.completionCheck)
                        .font(.callout)
                        .foregroundStyle(.paneSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .textSelection(.enabled)
            Spacer(minLength: 8)
            if step.status != .done {
                Button("Start in Chat") { window.startPlanStep(step.id) }
                    .help("Open a chat with this step and its completion check")
            }
        }
        .padding(10)
        .paneCardSurface(cornerRadius: 8)
    }

    private func stepSymbol(_ status: PlanStep.Status) -> String {
        switch status {
        case .done: return "checkmark.circle.fill"
        case .started: return "circle.lefthalf.filled"
        case .blocked: return "exclamationmark.octagon"
        case .deferred: return "clock"
        case .todo: return "circle"
        }
    }
}
