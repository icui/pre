import AppKit
import EditorCore
import PreWorkspaceUI
import SwiftUI

/// The window's side of the project plan: where its entries and chats open, and its settings.
extension WorkspaceWindowModel: PlanHost {
    var planWorkspace: URL? { mainFolder }
    var planProjectName: String? { projectName }
    var keepsPlanOutOfGit: Bool { keepsDotPreOutOfGit }
    var focusedPlanStepID: String? { area.activeEntry.flatMap(SmartEntry.parsePlanStepID) }
    var planModelScope: AgentModelCatalogScope { .local }

    var planFolderSettings: PlanFolderSettings {
        PlanFolderSettings(workspace: workspaceSettingsLayer?.values[SettingKey.planFolder.rawValue]?.stringValue,
                           global: SettingsManager.shared.globalResolved().string(for: .planFolder),
                           isMalformed: workspaceSettingsLayer?.isMalformed == true)
    }

    func setPlanFolder(_ folder: String?) {
        SettingsManager.shared.setWorkspace(folder.map(SettingValue.string), forKey: SettingKey.planFolder.rawValue, in: self)
    }

    func refreshPlanModels() async {
        await AgentModelStore.shared.refreshCodexCatalog(codexHome: agentProfile?.configFolder(for: .codex))
    }

    func showPlan() { showPlan(asPopup: nil) }

    func showPlan(asPopup: Bool?) {
        guard mainFolder != nil else { return }
        sidebarClose.unhide(SmartEntry.planID)
        let entry = SmartEntry.plan(for: plan.document)
        if let asPopup { open(entry, asPopup: asPopup) } else { openFromView(entry) }
    }

    func revealPlanInSidebar() { sidebarClose.unhide(SmartEntry.planID) }

    func openPlanStep(_ step: PlanStep, placement: LinkPlacement) {
        openLink(.planStep(step), placement: placement, from: SmartEntry.planID)
    }

    func showPlanStep(_ step: PlanStep, replacing current: SmartEntry.ID) {
        let next = SmartEntry.planStep(step)
        if area.popup?.entry == current {
            if area.layout.pane(containing: next.id) != nil {
                open(next)
            } else if area.popups.contains(where: { $0.entry == next.id }) {
                openLink(next, from: SmartEntry.planID)
            } else {
                area.replaceTopPopup(next)
                renamePopupEntry(current, next)
                syncSelection()
            }
        } else if let pane = area.layout.pane(containing: current) {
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

    func returnToPlan() {
        if let top = area.popup?.entry, SmartEntry.parsePlanStepID(top) != nil {
            if area.popups.dropLast().contains(where: { $0.entry == SmartEntry.planID }) {
                _ = dismissPopupForEscape()
                return
            }
            if let pane = area.layout.pane(containing: SmartEntry.planID) {
                _ = dismissPopupForEscape()
                area.focus(pane)
                syncSelection()
                return
            }
        }
        showPlan()
    }

    func openPlanFile(_ url: URL) { openLink(.file(url, relativeTo: mainFolder)) }

    func openPlanChat(_ id: SmartEntry.ID, placement: LinkPlacement) {
        if let chat = chats.session(id) { openLink(chat.entry, placement: placement) }
    }

    func startPlanChat(_ request: PlanChatRequest) {
        newChat(prompt: request.prompt ?? "", attachments: request.attachments, permission: request.permission, skills: request.skills,
                stepID: request.stepID, provider: request.provider, model: request.model)
    }

    func planStepsChanged() {
        let gone = orderedOpenSidebarEntryIDs.filter { SmartEntry.parsePlanStepID($0) != nil && plan.stepEntry($0) == nil }
        guard !gone.isEmpty else { return }
        var area = self.area
        for id in gone { area.remove(id) }
        self.area = area
        syncSelection()
    }

    /// ⌘Z asks the plan's own store (FileOperationsUI.swift).
    var planUndoManager: UndoManager? { nil }
    func planFolderChanged() { refreshGit() }

    /// Takes the keyboard from the plan's fields, so ⌘Z undoes the saved change instead of idle typing.
    func resignPlanTextFocus() {
        guard let responder = window?.firstResponder as? NSTextView, activeEditorBuffer?.textView !== responder else { return }
        window?.makeFirstResponder(nil)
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
