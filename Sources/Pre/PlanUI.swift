import AppKit
import EditorCore
import SwiftUI

/// The project plan (PLAN step 17): saved from a Plan chat to `.pre/plan.md`, shown as the
/// Plan entry, and delegated a step at a time to a chat.
extension WorkspaceWindowModel {
    /// Reads `.pre/plan.md`. When it's gone (deleted here or on disk), the Plan entry and its views go too.
    func reloadPlan() {
        let plan = mainFolder.flatMap(ProjectPlan.load)
        guard plan != projectPlan else { return }
        guard plan == nil else { return projectPlan = plan }
        var area = self.area
        area.remove(SmartEntry.planID)
        withAnimation(Motion.layout) {
            self.area = area
            projectPlan = nil
        }
        syncSelection()
    }

    func planEntry(_ plan: ProjectPlan) -> SmartEntry {
        .plan(nextStep: plan.nextStepIndex.map { plan.steps[$0].title })
    }

    /// True when `plan` matches the saved plan, ignoring step status.
    func isSavedPlan(_ plan: ProjectPlan) -> Bool {
        guard let saved = projectPlan else { return false }
        return saved.goal == plan.goal && saved.blockers == plan.blockers
            && saved.steps.map { [$0.title, $0.doneWhen] } == plan.steps.map { [$0.title, $0.doneWhen] }
    }

    /// Save as Project Plan from a chat reply. Replacing a different saved plan asks first;
    /// steps with the same title keep their done or started status.
    func savePlanFromChat(_ plan: ProjectPlan) {
        guard mainFolder != nil else { return NSSound.beep() }
        guard let saved = projectPlan else { return writePlan(plan) }
        var merged = plan
        for index in merged.steps.indices {
            if let old = saved.steps.first(where: { $0.title.caseInsensitiveCompare(merged.steps[index].title) == .orderedSame }) {
                merged.steps[index].status = old.status
            }
        }
        let alert = NSAlert()
        alert.messageText = "Replace the project plan?"
        alert.informativeText = "The saved plan’s goal is “\(saved.goal)”. Steps with the same title keep their status."
        alert.addButton(withTitle: "Replace")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        let replace = { [weak self] in self?.writePlan(merged) }
        if let window {
            alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { replace() } }
        } else if alert.runModal() == .alertFirstButtonReturn {
            replace()
        }
    }

    func writePlan(_ plan: ProjectPlan) {
        guard let mainFolder else { return }
        do {
            try plan.save(main: mainFolder, keepOutOfGit: keepsDotPreOutOfGit)
            withAnimation(Motion.layout) { projectPlan = plan }
            sidebarClose.unhide(SmartEntry.planID)
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "Couldn’t Save the Plan"
            alert.runModal()
        }
    }

    func setPlanStep(_ index: Int, status: ProjectPlan.Step.Status) {
        guard var plan = projectPlan, plan.steps.indices.contains(index) else { return }
        plan.steps[index].status = status
        writePlan(plan)
    }

    /// Start in Chat: marks the step started and opens a chat with the step, its intended
    /// outcome and the goal in the message field, ready to send.
    func startPlanStep(_ index: Int) {
        guard let plan = projectPlan, plan.steps.indices.contains(index) else { return }
        if plan.steps[index].status == .todo { setPlanStep(index, status: .started) }
        newChat(prompt: plan.delegationPrompt(for: index), attachments: [])
    }

    /// Revise in Chat: a read-only chat with the `plan` skill and the saved plan attached.
    func revisePlanInChat() {
        guard let plan = projectPlan else { return }
        let attachment = ChatAttachment(kind: .file, title: "plan.md", text: plan.markdown, path: ".pre/plan.md")
        newChat(attachments: [attachment], permission: .readOnly, skills: ["plan"])
    }

    /// Delete Plan: removes `.pre/plan.md` after asking; the Plan entry and its views go.
    func confirmDeletePlan() {
        guard let mainFolder, let plan = projectPlan else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete the project plan?"
        alert.informativeText = "“\(plan.goal)” and its \(plan.steps.count) steps are removed from .pre/plan.md. Chats about it stay."
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        let delete = { [weak self] in
            guard let self else { return }
            do {
                try FileManager.default.removeItem(at: ProjectPlan.url(main: mainFolder))
            } catch {
                NSAlert(error: error).runModal()
                return
            }
            self.reloadPlan()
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
}

/// The Plan entry's view: goal, the next step, all steps with their status, and blockers.
struct PlanView: View {
    @ObservedObject var window: WorkspaceWindowModel

    var body: some View {
        if let plan = window.projectPlan {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Goal").font(.caption).foregroundStyle(.paneSecondary)
                        Text(plan.goal).font(.title3.weight(.semibold)).textSelection(.enabled)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Steps").font(.caption).foregroundStyle(.paneSecondary)
                        ForEach(Array(plan.steps.enumerated()), id: \.offset) { index, step in
                            stepRow(step, index: index, isNext: index == plan.nextStepIndex)
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Blockers").font(.caption).foregroundStyle(.paneSecondary)
                        if plan.blockers.isEmpty {
                            Text("None").foregroundStyle(.paneSecondary)
                        }
                        ForEach(plan.blockers, id: \.self) { blocker in
                            Label(blocker, systemImage: "exclamationmark.octagon").textSelection(.enabled)
                        }
                    }
                    HStack {
                        Button("Revise in Chat") { window.revisePlanInChat() }
                        Button("Open plan.md") {
                            if let main = window.mainFolder { window.openFile(ProjectPlan.url(main: main), relativeTo: main) }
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
                Text("Draft one in a chat with the plan skill attached, then click Save as Project Plan.")
            }
        }
    }

    private func stepRow(_ step: ProjectPlan.Step, index: Int, isNext: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button {
                window.setPlanStep(index, status: step.status == .done ? .todo : .done)
            } label: {
                Image(systemName: step.status == .done ? "checkmark.circle.fill"
                      : step.status == .started ? "circle.lefthalf.filled" : "circle")
                    .foregroundStyle(step.status == .done ? AnyShapeStyle(.tint) : AnyShapeStyle(.paneSecondary))
            }
            .buttonStyle(.plain)
            .help(step.status == .done ? "Mark as Not Done" : "Mark as Done")
            .accessibilityLabel(step.status == .done ? "Mark step \(index + 1) as not done" : "Mark step \(index + 1) as done")
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("\(index + 1). \(step.title)")
                        .fontWeight(isNext ? .semibold : .regular)
                        .strikethrough(step.status == .done)
                    if isNext { Text("Next").font(.caption).foregroundStyle(.tint) }
                    if step.status == .started { Text("Started").font(.caption).foregroundStyle(.paneSecondary) }
                }
                if !step.doneWhen.isEmpty {
                    Text("Done when: " + step.doneWhen)
                        .font(.callout)
                        .foregroundStyle(.paneSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .textSelection(.enabled)
            Spacer(minLength: 8)
            if step.status != .done {
                Button("Start in Chat") { window.startPlanStep(index) }
                    .help("Open a chat with this step and how to tell it’s done")
            }
        }
        .padding(10)
        .paneCardSurface(cornerRadius: 8)
    }
}
