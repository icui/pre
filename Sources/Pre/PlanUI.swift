import AppKit
import EditorCore
import PreWorkspaceUI
import SwiftUI

/// The structured project plan (PLAN steps 19f–19g): stored as one JSON file per item in the main
/// checkout's `.pre/plan/`, updated through typed `PlanOperation`s with in-memory undo, watched
/// for outside edits, and edited in place in the persistent Plan pane.
extension WorkspaceWindowModel {
    var workspacePlanFolderSetting: String? {
        workspaceSettingsLayer?.values[SettingKey.planFolder.rawValue]?.stringValue
    }

    var globalPlanFolderSetting: String {
        SettingsManager.shared.globalResolved().string(for: .planFolder)
    }

    /// Ensures `planStore`, `planLocation`, and watchers point at the resolved plan directory for
    /// `mainFolder` (workspace `plan.folder` → `.pre-plan` → standard committed folder → global
    /// `plan.folder` → main checkout's `.pre/plan/`).
    func syncPlanStoreLocation() {
        guard let mainFolder else {
            planWatcher?.stop()
            planWatcher = nil
            planProposalWatcher?.stop()
            planProposalWatcher = nil
            planStore = nil
            planLocation = nil
            planProposals = []
            clearPlanState(removePane: true)
            return
        }
        let resolved: ResolvedPlanLocation
        do {
            resolved = try PlanLocation.resolve(
                for: mainFolder,
                configuredFolder: workspacePlanFolderSetting,
                defaultFolder: globalPlanFolderSetting,
                readWorkspaceSettings: false
            )
        } catch {
            planWatcher?.stop()
            planWatcher = nil
            planStore = nil
            planLocation = nil
            planLoadError = error.localizedDescription
            clearPlanState(removePane: false)
            return
        }
        planLocation = resolved
        if let store = planStore, store.planDirectory.path == resolved.directory.path, store.location == resolved {
            store.keepOutOfGit = keepsDotPreOutOfGit
            return
        }
        planWatcher?.stop()
        let store = PlanStore(
            planDirectory: resolved.directory,
            preFolderMain: resolved.preFolderMain,
            workspace: mainFolder,
            location: resolved,
            keepOutOfGit: keepsDotPreOutOfGit
        )
        planStore = store
        planWatcher = PlanFolderWatcher(planDirectory: store.planDirectory) { [weak self] in
            self?.reloadPlan()
        }
        planProposalWatcher?.stop()
        planProposalWatcher = PlanFolderWatcher(
            planDirectory: PlanProposalStore(workspace: mainFolder, planLocation: resolved).directory
        ) { [weak self] in
            self?.reloadPlanProposals()
        }
        reloadPlanProposals()
    }

    // MARK: - Agent Proposals (step 19h)

    /// Re-reads `.pre/plan-local/proposals/` after `pre-mcp` writes one or the person answers one.
    func reloadPlanProposals() {
        guard let mainFolder else { return }
        let proposalStore = PlanProposalStore(workspace: mainFolder, planLocation: planLocation)
        let loaded = proposalStore.loadAll().map { proposal in
            // Anchor a newly arrived proposal after its chat's latest message, where the agent made it.
            guard proposal.afterMessageID == nil, !proposal.isSettled, let chatID = proposal.chatID,
                  let anchor = chats.session(chatID)?.messages.last?.id else { return proposal }
            var anchored = proposal
            anchored.afterMessageID = anchor
            try? proposalStore.save(anchored)
            return anchored
        }
        if loaded != planProposals {
            withAnimation(Motion.spring) { planProposals = loaded }
        }
    }

    /// Proposals still waiting for an answer, optionally from one chat.
    func pendingPlanProposals(chatID: SmartEntry.ID? = nil) -> [PlanProposal] {
        planProposals.filter { !$0.isSettled && (chatID == nil || $0.chatID == chatID) }
    }

    /// Accepts one proposed operation: applies it as the agent (one ⌘Z step) or shows why it can't.
    func acceptPlanProposal(_ proposalID: String, item itemID: Int) {
        syncPlanStoreLocation()
        guard let mainFolder, let store = planStore,
              let proposal = planProposals.first(where: { $0.id == proposalID }) else { return }
        do {
            let updated = try PlanProposalStore(workspace: mainFolder, planLocation: planLocation).accept(itemID, of: proposal, in: store)
            if updated.items.first(where: { $0.id == itemID })?.state == .accepted {
                resignPlanTextFocus()
                notePlanUndoSequence()
                withAnimation(Motion.spring) {
                    projectPlan = store.document
                    syncSelectedPlanStep()
                }
                sidebarClose.unhide(SmartEntry.planID)
                planMutationRevision += 1
            }
        } catch {
            presentPlanError(error, title: "Couldn’t Accept the Change")
        }
        reloadPlanProposals()
    }

    /// Rejects one proposed operation; the plan isn't touched.
    func rejectPlanProposal(_ proposalID: String, item itemID: Int) {
        guard let mainFolder, let proposal = planProposals.first(where: { $0.id == proposalID }) else { return }
        do {
            try PlanProposalStore(workspace: mainFolder, planLocation: planLocation).reject(itemID, of: proposal)
        } catch {
            presentPlanError(error, title: "Couldn’t Reject the Change")
        }
        reloadPlanProposals()
    }

    /// Accepts or rejects every pending operation of a proposal, in order.
    func answerAllPlanProposal(_ proposalID: String, accept: Bool) {
        guard let proposal = planProposals.first(where: { $0.id == proposalID }) else { return }
        for item in proposal.pendingItems {
            if accept { acceptPlanProposal(proposalID, item: item.id) } else { rejectPlanProposal(proposalID, item: item.id) }
        }
    }

    /// Reads the plan folder from disk. When it's gone, clears `projectPlan` while keeping the
    /// persistent Plan entry/pane available on its empty state.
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
            syncSelectedPlanStep()
            planMutationRevision += 1
        } else {
            clearPlanState(removePane: false)
        }
    }

    private func clearPlanState(removePane: Bool) {
        if removePane {
            var area = self.area
            area.remove(SmartEntry.planID)
            for id in orderedOpenSidebarEntryIDs where SmartEntry.parsePlanStepID(id) != nil {
                area.remove(id)
            }
            withAnimation(Motion.spring) {
                self.area = area
                projectPlan = nil
                selectedPlanStepID = nil
            }
            syncSelection()
        } else if projectPlan != nil || selectedPlanStepID != nil {
            withAnimation(Motion.spring) {
                projectPlan = nil
                selectedPlanStepID = nil
            }
            pruneStalePlanStepEntries()
        }
        planMutationRevision += 1
    }

    var planEntry: SmartEntry {
        .plan(for: projectPlan)
    }

    /// Resolves a `plan-step:<id>` smart entry when that active step still exists in the plan.
    func planStepEntry(_ id: SmartEntry.ID) -> SmartEntry? {
        guard folders.main != nil,
              let stepID = SmartEntry.parsePlanStepID(id),
              let step = projectPlan?.step(id: stepID),
              !step.archived else { return nil }
        return .planStep(step)
    }

    /// Removes open panes or popups for plan steps that were deleted, archived, or belong to a cleared plan.
    func pruneStalePlanStepEntries() {
        let staleIDs = orderedOpenSidebarEntryIDs.filter { id in
            guard let stepID = SmartEntry.parsePlanStepID(id) else { return false }
            guard let step = projectPlan?.step(id: stepID) else { return true }
            return step.archived
        }
        guard !staleIDs.isEmpty else { return }
        var area = self.area
        for id in staleIDs {
            area.remove(id)
        }
        self.area = area
        syncSelection()
    }

    /// Opens a single plan step's detail card as a popup (or pane/split via ⌥/⌘-click).
    func openPlanStep(_ stepID: String, placement: LinkPlacement = .forClick) {
        guard let step = projectPlan?.step(id: stepID), !step.archived else { return }
        selectedPlanStepID = stepID
        openLink(.planStep(step), placement: placement, from: SmartEntry.planID)
    }

    /// Navigates an open step popup or docked step pane in place to another step (prev/next or blocker).
    func showPlanStep(replacing currentEntryID: SmartEntry.ID, with stepID: String) {
        guard let step = projectPlan?.step(id: stepID), !step.archived else { return }
        let next = SmartEntry.planStep(step)
        selectedPlanStepID = stepID
        guard next.id != currentEntryID else { return }
        if area.popup?.entry == currentEntryID {
            if area.layout.pane(containing: next.id) != nil {
                open(next)
            } else if area.popups.contains(where: { $0.entry == next.id }) {
                openLink(next, from: SmartEntry.planID)
            } else {
                area.replaceTopPopup(next)
                renamePopupEntry(currentEntryID, next)
                syncSelection()
            }
        } else if let pane = area.layout.pane(containing: currentEntryID) {
            if let existing = area.layout.pane(containing: next.id) {
                area.focus(existing)
            } else {
                area.open(next, at: .replace(pane))
            }
            syncSelection()
            saveArea()
        } else {
            openLink(next, from: SmartEntry.planID)
        }
    }

    /// Jumps from a standalone step popup/pane to a Plan section (Decisions, Log) and focuses Plan.
    func openPlanSectionFromStep(_ section: PlanPaneSection) {
        selectedPlanSection = section
        if let top = area.popup?.entry, SmartEntry.parsePlanStepID(top) != nil {
            if area.popups.dropLast().contains(where: { $0.entry == SmartEntry.planID }) {
                _ = dismissPopupForEscape()
                return
            }
            if let planPane = area.layout.pane(containing: SmartEntry.planID) {
                _ = dismissPopupForEscape()
                area.focus(planPane)
                syncSelection()
                return
            }
        }
        showPlan()
    }

    /// The step targeted by Plan commands: the focused step popup/pane when one is active,
    /// otherwise the step selected in the Plan pane.
    var activePlanStepID: String? {
        if let active = area.activeEntry, let stepID = SmartEntry.parsePlanStepID(active),
           let step = projectPlan?.step(id: stepID), !step.archived {
            return stepID
        }
        return selectedPlanStepID
    }

    var planCommandContext: PlanCommandContext {
        PlanCommandContext(
            hasMainFolder: mainFolder != nil,
            document: projectPlan,
            selectedStepID: activePlanStepID
        )
    }

    var planUndoTitle: String? {
        guard let title = planStore?.undoActionTitle else { return nil }
        return "Undo " + title
    }

    var planRedoTitle: String? {
        guard let title = planStore?.redoActionTitle else { return nil }
        return "Redo " + title
    }

    func syncSelectedPlanStep() {
        pruneStalePlanStepEntries()
        guard let plan = projectPlan else {
            selectedPlanStepID = nil
            return
        }
        if let current = selectedPlanStepID, let step = plan.step(id: current), !step.archived {
            return
        }
        selectedPlanStepID = plan.nextStep?.id ?? plan.activeSteps.first?.id
    }

    /// Ensures the Plan pane is visible when a Plan command is triggered from menus or ⌘L.
    func showPlan(asPopup: Bool? = nil) {
        guard mainFolder != nil else { return }
        sidebarClose.unhide(SmartEntry.planID)
        if let asPopup {
            open(planEntry, asPopup: asPopup)
        } else {
            openFromView(planEntry)
        }
    }

    @discardableResult
    func createPlan(goal: String, intent: String = "") -> Bool {
        syncPlanStoreLocation()
        guard let store = planStore else { return false }
        let trimmedGoal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedGoal = trimmedGoal.isEmpty ? (mainFolder?.lastPathComponent ?? "Project Plan") : trimmedGoal
        do {
            let created = try store.createPlan(goal: resolvedGoal, intent: intent, actor: .human)
            planLoadError = nil
            planEmptyGoalDraft = ""
            withAnimation(Motion.spring) {
                projectPlan = created
                selectedPlanSection = .steps
                selectedPlanStepID = nil
            }
            sidebarClose.unhide(SmartEntry.planID)
            planMutationRevision += 1
            if planLocation?.isCommitted == true { refreshGit() }
            return true
        } catch {
            presentPlanError(error, title: "Couldn’t Create the Plan")
            return false
        }
    }

    func createPlanFromCommand() {
        guard mainFolder != nil else { return }
        showPlan()
        if projectPlan == nil {
            let draft = planEmptyGoalDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            if createPlan(goal: draft), draft.isEmpty {
                planGoalFocusRequest += 1
            }
        }
    }

    /// Draft with Agent: opens a Plan chat with the `plan` skill pinned so the person can
    /// draft a new plan (attaching any existing Markdown notes via `+`).
    func draftPlanWithAgent() {
        guard mainFolder != nil else { return }
        // The agent proposes into an existing plan, so start one from the goal field (or the folder name).
        if projectPlan == nil, !createPlan(goal: planEmptyGoalDraft) { return }
        let prompt = "Help me draft the project plan for this workspace. Ask clarifying questions if needed, then propose the goal, initial steps with completion checks, and any key decisions or open questions."
        newChat(prompt: prompt, attachments: [], permission: .plan, skills: ["plan"])
    }

    @discardableResult
    func applyPlanOperation(
        _ operation: PlanOperation,
        actor: PlanActor = .human,
        resignTextFocus: Bool = false
    ) -> PlanMutation? {
        applyPlanOperations([operation], label: operation.actionTitle, actor: actor, resignTextFocus: resignTextFocus)
    }

    @discardableResult
    func applyPlanOperations(
        _ operations: [PlanOperation],
        label: String? = nil,
        actor: PlanActor = .human,
        resignTextFocus: Bool = false,
        animated: Bool = true
    ) -> PlanMutation? {
        guard !operations.isEmpty else { return nil }
        syncPlanStoreLocation()
        guard let store = planStore else { return nil }
        do {
            let mutation = try store.apply(operations, label: label, actor: actor)
            planLoadError = nil
            if mutation.didChange {
                if resignTextFocus { resignPlanTextFocus() }
                notePlanUndoSequence()
                let updateState = {
                    self.projectPlan = store.document
                    self.syncSelectedPlanStep()
                }
                if animated {
                    withAnimation(Motion.spring, updateState)
                } else {
                    var tx = Transaction()
                    tx.disablesAnimations = true
                    withTransaction(tx, updateState)
                }
                sidebarClose.unhide(SmartEntry.planID)
                planMutationRevision += 1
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
                resignPlanTextFocus()
                withAnimation(Motion.spring) {
                    projectPlan = store.document
                    syncSelectedPlanStep()
                }
                planMutationRevision += 1
            }
        } catch {
            presentPlanError(error, title: "Couldn’t Undo Plan Change")
        }
    }

    func redoPlan() {
        guard let store = planStore, store.canRedo else { return }
        do {
            if try store.redo() != nil {
                resignPlanTextFocus()
                notePlanUndoSequence()
                withAnimation(Motion.spring) {
                    projectPlan = store.document
                    syncSelectedPlanStep()
                }
                planMutationRevision += 1
            }
        } catch {
            presentPlanError(error, title: "Couldn’t Redo Plan Change")
        }
    }

    /// Resigns keyboard focus when a Plan pane TextField/TextEditor was focused so subsequent ⌘Z
    /// undoes the just-committed Plan operation instead of an idle field editor.
    func resignPlanTextFocus() {
        guard let responder = window?.firstResponder as? NSTextView else { return }
        if activeEditorBuffer?.textView === responder { return }
        window?.makeFirstResponder(nil)
    }

    // MARK: - Step Actions (routed through CommandRegistry)

    func addPlanStepFromCommand() {
        guard let plan = projectPlan else { return }
        showPlan()
        let id = PlanStepOrdering.nextSuggestedStepID(in: plan)
        if applyPlanOperation(.addStep(id: id, title: "New Step"), resignTextFocus: false) != nil {
            selectedPlanSection = .steps
            selectedPlanStepID = id
            planStepIDToFocus = id
        }
    }

    func deleteSelectedPlanStep() {
        guard let stepID = activePlanStepID else { return }
        deletePlanStep(stepID)
    }

    func deletePlanStep(_ stepID: String) {
        _ = applyPlanOperation(.deleteStep(id: stepID), resignTextFocus: true)
    }

    func moveSelectedPlanStep(up: Bool) {
        guard let stepID = activePlanStepID else { return }
        movePlanStep(stepID, up: up)
    }

    func movePlanStep(_ stepID: String, up: Bool) {
        guard let plan = projectPlan else { return }
        let op = up
            ? PlanStepOrdering.moveUpOperation(stepID: stepID, in: plan)
            : PlanStepOrdering.moveDownOperation(stepID: stepID, in: plan)
        guard let op else { return }
        _ = applyPlanOperation(op, resignTextFocus: true)
    }

    @discardableResult
    func dropPlanStep(
        _ stepID: String,
        toGroup group: PlanDocument.StepGroup,
        before targetStepID: String?,
        animated: Bool = true
    ) -> Bool {
        guard let plan = projectPlan else { return false }
        let ops = PlanStepOrdering.moveOperations(moving: stepID, toGroup: group, before: targetStepID, in: plan)
        guard !ops.isEmpty else { return false }
        return applyPlanOperations(ops, label: "Move Step", resignTextFocus: true, animated: animated) != nil
    }

    func setSelectedPlanStepStatus(_ status: PlanStep.Status) {
        guard let stepID = activePlanStepID else { return }
        setPlanStepStatus(stepID, status: status)
    }

    func setPlanStepStatus(_ stepID: String, status: PlanStep.Status) {
        _ = applyPlanOperation(.setStepStatus(id: stepID, status: status), resignTextFocus: true)
    }

    func clearPlanNext() {
        guard let plan = projectPlan,
              !plan.currentState.next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        _ = applyPlanOperation(.setCurrentState(next: ""), resignTextFocus: true)
    }

    func completePlanHumanCheck(at index: Int) {
        guard let plan = projectPlan,
              index >= 0, index < plan.currentState.needsHumanCheck.count else { return }
        var list = plan.currentState.needsHumanCheck
        list.remove(at: index)
        _ = applyPlanOperation(.setCurrentState(needsHumanCheck: list), resignTextFocus: true)
    }

    func archiveDonePlanSteps() {
        guard projectPlan?.steps(in: .done).isEmpty == false else { return }
        _ = applyPlanOperation(.archiveDoneSteps, resignTextFocus: true)
    }

    func startSelectedPlanStep() {
        guard let stepID = activePlanStepID else { return }
        startPlanStep(stepID)
    }

    /// Start in Chat: marks the step started if still todo and opens a CLI-agent chat linked to
    /// `stepID` with a short delegation prompt so the agent reads fresh step details via `pre-mcp`.
    func startPlanStep(_ stepID: String, provider: ChatProvider? = nil, model: String? = nil) {
        guard let plan = projectPlan, let step = plan.step(id: stepID) else { return }
        if step.status == .todo {
            setPlanStepStatus(stepID, status: .started)
        }
        guard let prompt = (projectPlan ?? plan).delegationPrompt(forStepID: stepID) else { return }
        newChat(prompt: prompt, attachments: [], stepID: stepID, provider: provider, model: model)
    }

    // MARK: - Docs, Decisions, Open Questions, Log Actions

    func choosePlanDocFromWorkspace(linkedStepID: String? = nil) {
        guard let mainFolder, projectPlan != nil else { return }
        let panel = NSOpenPanel()
        panel.title = "Link Document to Plan"
        panel.prompt = "Link"
        panel.directoryURL = mainFolder
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            guard let relative = FileNode.relativePath(of: url, from: mainFolder) else {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "Choose a File Inside This Workspace"
                alert.informativeText = "Linked plan docs must use a path relative to “\(mainFolder.lastPathComponent)”."
                alert.runModal()
                return
            }
            _ = self.addPlanDoc(path: relative, linkedStepID: linkedStepID)
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(panel.runModal())
        }
    }

    @discardableResult
    func addPlanDoc(path: String, title: String = "", note: String = "", linkedStepID: String? = nil) -> Bool {
        guard let plan = projectPlan else { return false }
        let normalized: String
        do {
            normalized = try PlanLocation.normalizedDocPath(path)
        } catch {
            presentPlanError(error, title: "Couldn’t Link Document")
            return false
        }
        // If a doc for this path already exists and we're linking it to a step, attach the stepID.
        if let existing = plan.docs.first(where: { $0.path.caseInsensitiveCompare(normalized) == .orderedSame }) {
            var updatedSteps = existing.stepIDs
            if let linkedStepID, !updatedSteps.contains(linkedStepID) {
                updatedSteps.append(linkedStepID)
            }
            var ops: [PlanOperation] = []
            if existing.archived {
                ops.append(.setDocArchived(id: existing.id, archived: false))
            }
            if updatedSteps != existing.stepIDs {
                ops.append(.updateDoc(id: existing.id, stepIDs: updatedSteps))
            }
            if !ops.isEmpty {
                return applyPlanOperations(ops, label: "Link Doc", resignTextFocus: true) != nil
            }
            if linkedStepID == nil {
                selectedPlanSection = .docs
            }
            return true
        }
        let id = PlanStepOrdering.slugID(from: normalized, prefix: "doc", existing: plan.docs.map(\.id))
        let stepIDs = linkedStepID.map { [$0] } ?? []
        let optionalTitle: String? = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : title
        let ok = applyPlanOperation(
            .addDoc(id: id, path: normalized, title: optionalTitle, note: note, stepIDs: stepIDs),
            resignTextFocus: true
        ) != nil
        if ok && linkedStepID == nil {
            showPlan()
            selectedPlanSection = .docs
        }
        return ok
    }

    func toggleDoc(_ docID: String, linkedToStep stepID: String) {
        guard let doc = projectPlan?.doc(id: docID) else { return }
        var stepIDs = doc.stepIDs
        if let index = stepIDs.firstIndex(of: stepID) {
            stepIDs.remove(at: index)
        } else {
            stepIDs.append(stepID)
        }
        _ = applyPlanOperation(.updateDoc(id: docID, stepIDs: stepIDs), resignTextFocus: true)
    }

    func addPlanDecisionFromCommand() {
        guard let plan = projectPlan else { return }
        showPlan()
        let id = PlanStepOrdering.slugID(from: "", prefix: "dec", existing: plan.decisions.map(\.id))
        let today = PlanJSON.isoCalendarDate(Date())
        if applyPlanOperation(
            .addDecision(id: id, title: "New Decision", body: "", status: .proposed, date: today, stepIDs: []),
            resignTextFocus: false
        ) != nil {
            selectedPlanSection = .decisions
        }
    }

    func addPlanQuestionFromCommand() {
        guard let plan = projectPlan else { return }
        showPlan()
        let id = PlanStepOrdering.slugID(from: "", prefix: "q", existing: plan.openQuestions.map(\.id))
        if applyPlanOperation(
            .addOpenQuestion(id: id, question: "New Open Question", notes: "", stepIDs: []),
            resignTextFocus: false
        ) != nil {
            selectedPlanSection = .decisions
        }
    }

    func addPlanLogEntryFromCommand() {
        guard let plan = projectPlan else { return }
        showPlan()
        let today = PlanJSON.isoCalendarDate(Date())
        let id = PlanStepOrdering.slugID(from: today, prefix: "log", existing: plan.logEntries.map(\.id))
        if applyPlanOperation(
            .addLogEntry(id: id, title: "Progress Note", date: today, stepIDs: [], body: ""),
            resignTextFocus: false
        ) != nil {
            selectedPlanSection = .log
        }
    }

    /// Revise in Chat: a read-only chat with the `plan` skill and the current plan summary attached.
    func revisePlanInChat() {
        guard let plan = projectPlan else { return }
        let attachment = ChatAttachment(kind: .pane, title: "Plan", text: plan.summaryText)
        newChat(attachments: [attachment], permission: .plan, skills: ["plan"])
    }

    /// Opens a linked workspace-relative Markdown doc in a regular editor pane.
    func openPlanDoc(_ doc: PlanDoc) {
        guard let mainFolder else { return }
        let url = mainFolder.appending(path: doc.path, directoryHint: .notDirectory)
        guard FileManager.default.fileExists(atPath: url.path) else {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Document Not Found"
            alert.informativeText = "“\(doc.path)” does not exist inside \(mainFolder.lastPathComponent)."
            alert.runModal()
            return
        }
        openLink(.file(url, relativeTo: mainFolder))
    }

    func planDocExists(_ doc: PlanDoc) -> Bool {
        guard let mainFolder else { return false }
        let url = mainFolder.appending(path: doc.path, directoryHint: .notDirectory)
        return FileManager.default.fileExists(atPath: url.path)
    }

    // MARK: - Move Plan Folder (step 19i)

    /// Prompts for a workspace-relative destination folder and moves plan files between local
    /// `.pre/plan/` and a committed repo folder while keeping `.pre/plan-local/` local.
    func promptMovePlanFolder() {
        syncPlanStoreLocation()
        guard let current = planLocation, projectPlan != nil else { return }
        if workspaceSettingsLayer?.isMalformed == true {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Fix Workspace Settings First"
            alert.informativeText = "This workspace’s .pre/settings.json has a syntax error. Fix it before moving the plan folder."
            alert.runModal()
            return
        }
        let alert = NSAlert()
        alert.messageText = "Move Project Plan"
        if current.isCommitted {
            alert.informativeText = "Currently in \(current.relativePath)/ (committed). Enter .pre/plan to move it back to local storage, or another workspace-relative folder. Proposals and chat links stay local in .pre/."
        } else {
            alert.informativeText = "Currently in \(current.relativePath)/ (local). Enter a workspace-relative folder such as docs/plan to commit the plan with Git. Proposals and chat links stay local in .pre/."
        }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = current.isCommitted ? PlanLocation.defaultRelativePath : "docs/plan"
        field.stringValue = current.isCommitted ? PlanLocation.defaultRelativePath : "docs/plan"
        alert.accessoryView = field
        alert.addButton(withTitle: "Move")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "Choose Folder…")
        alert.window.initialFirstResponder = field

        let handle: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self else { return }
            MainActor.assumeIsolated {
                if response == .alertFirstButtonReturn {
                    _ = self.movePlan(to: field.stringValue)
                } else if response == .alertThirdButtonReturn {
                    self.chooseMovePlanDestinationFolder()
                }
            }
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: handle)
        } else {
            handle(alert.runModal())
        }
    }

    private func chooseMovePlanDestinationFolder() {
        guard let mainFolder, projectPlan != nil else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose Destination Folder for Plan"
        panel.prompt = "Move Here"
        panel.directoryURL = mainFolder
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            guard let relative = FileNode.relativePath(of: url, from: mainFolder) else {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "Choose a Folder Inside This Workspace"
                alert.informativeText = "The plan folder must live inside “\(mainFolder.lastPathComponent)”."
                alert.runModal()
                return
            }
            _ = self.movePlan(to: relative)
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(panel.runModal())
        }
    }

    @discardableResult
    func movePlan(to rawPath: String) -> Bool {
        syncPlanStoreLocation()
        guard let mainFolder, let current = planLocation, projectPlan != nil else { return false }
        let result: PlanMoveResult
        do {
            result = try PlanStore.movePlan(
                workspace: mainFolder,
                from: current,
                toRelativePath: rawPath,
                keepOutOfGit: keepsDotPreOutOfGit
            )
        } catch {
            presentPlanError(error, title: "Couldn’t Move the Plan")
            return false
        }

        let globalFolder = globalPlanFolderSetting.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.to.isCommitted {
            // Committed plans are discovered automatically via standard folders (`docs/plan`, `plan`)
            // or the committed `.pre-plan` pointer (both take precedence over any global `plan.folder`).
            // Clearing workspace `plan.folder` avoids pinning a location across Git branch switches.
            if workspacePlanFolderSetting != nil {
                SettingsManager.shared.resetWorkspace(key: SettingKey.planFolder.rawValue, in: self)
            }
        } else if result.to.relativePath == PlanLocation.defaultRelativePath {
            if globalFolder.isEmpty {
                if workspacePlanFolderSetting != nil {
                    SettingsManager.shared.resetWorkspace(key: SettingKey.planFolder.rawValue, in: self)
                }
            } else {
                SettingsManager.shared.setWorkspace(.string(PlanLocation.defaultRelativePath), forKey: SettingKey.planFolder.rawValue, in: self)
            }
        } else {
            SettingsManager.shared.setWorkspace(.string(result.to.relativePath), forKey: SettingKey.planFolder.rawValue, in: self)
        }
        reloadPlan()
        refreshGit()
        return true
    }

    /// Archive Plan: moves the active plan's files into `.pre/plan-archive/<date-slug>/` alongside a
    /// generated `PLAN.md` summary, leaving the Plan entry on its empty state.
    func archivePlan() {
        syncPlanStoreLocation()
        guard let store = planStore, projectPlan != nil else { return }
        let wasCommitted = planLocation?.isCommitted == true
        do {
            _ = try store.archivePlan()
        } catch {
            presentPlanError(error, title: "Couldn’t Archive the Plan")
            return
        }
        clearPlanState(removePane: false)
        if wasCommitted { refreshGit() }
    }

    /// Delete Plan: removes the plan folder after asking; the Plan entry stays persistent on its empty state.
    func confirmDeletePlan() {
        guard let store = planStore, let plan = projectPlan else { return }
        let folderLabel = planLocation?.relativePath ?? store.planDirectory.lastPathComponent
        let wasCommitted = planLocation?.isCommitted == true
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete the project plan?"
        alert.informativeText = "“\(plan.overview.goal)” and its \(plan.steps.count) steps will be removed from \(folderLabel)/. Chats about it stay."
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
            self.clearPlanState(removePane: false)
            if wasCommitted { self.refreshGit() }
        }
        if let window {
            alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { delete() } }
        } else if alert.runModal() == .alertFirstButtonReturn {
            delete()
        }
    }

    private func presentPlanError(_ error: Error, title: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }
}

/// Workspace › Plan: exposes Plan actions from `CommandRegistry` in the menu bar alongside ⌘L.
struct PlanMenu: View {
    let window: WorkspaceWindowModel?

    var body: some View {
        Menu("Plan") {
            windowCommandButton(.showPlan, window)
            windowCommandButton(.newPlan, window)
            windowCommandButton(.draftPlanWithAgent, window)
            Divider()
            windowCommandButton(.addPlanStep, window)
            windowCommandButton(.movePlanStepUp, window)
            windowCommandButton(.movePlanStepDown, window)
            Menu("Step Status") {
                windowCommandButton(.markPlanStepTodo, window)
                windowCommandButton(.markPlanStepStarted, window)
                windowCommandButton(.markPlanStepBlocked, window)
                windowCommandButton(.markPlanStepDone, window)
                windowCommandButton(.markPlanStepDeferred, window)
            }
            windowCommandButton(.startPlanStepInChat, window)
            windowCommandButton(.deletePlanStep, window)
            windowCommandButton(.archiveDonePlanSteps, window)
            Divider()
            windowCommandButton(.addPlanDoc, window)
            windowCommandButton(.addPlanDecision, window)
            windowCommandButton(.addPlanQuestion, window)
            windowCommandButton(.addPlanLogEntry, window)
            Divider()
            windowCommandButton(.revisePlanInChat, window)
            windowCommandButton(.movePlanFolder, window)
            windowCommandButton(.archivePlan, window)
            windowCommandButton(.deletePlan, window)
        }
    }
}
