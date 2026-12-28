#if os(iOS)
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI

/// The window's side of the project plan: where its entries and chats open, and its settings.
/// The plan itself and its views are shared with the Mac (`PreWorkspaceUI`).
extension IPadModel: PlanHost {
    var planWorkspace: URL? { workspace?.root }
    var keepsPlanOutOfGit: Bool { true }
    var focusedPlanStepID: String? { area.activeEntry.flatMap(SmartEntry.parsePlanStepID) }
    var planUndoManager: UndoManager? { undoManager }

    var planModelScope: AgentModelCatalogScope {
        runHost.map { .host($0.id, profile: chatProfileName(for: $0)) } ?? .local
    }

    var planFolderSettings: PlanFolderSettings {
        let layer = workspace.map { SettingsFile.load(url: SettingsFile.workspaceURL(mainFolder: $0.root), kind: .workspace) }
        return PlanFolderSettings(workspace: layer?.values[SettingKey.planFolder.rawValue]?.stringValue,
                                  global: settings.string(for: .planFolder), isMalformed: layer?.isMalformed == true)
    }

    func setPlanFolder(_ folder: String?) {
        guard let root = workspace?.root else { return }
        do {
            try SettingsFile.update(key: SettingKey.planFolder.rawValue, value: folder.map(SettingValue.string),
                                    in: SettingsFile.workspaceURL(mainFolder: root), kind: .workspace, createPreFolder: root)
        } catch {
            message = error.localizedDescription
        }
    }

    func refreshPlanModels() async {
        if let runHost { refreshHostModels([.claude, .codex, .antigravity], on: runHost) }
    }

    // MARK: Opening

    func showPlan() {
        guard workspace != nil else { return }
        let entry = SmartEntry.plan(for: plan.document)
        sidebarClose.unhide(entry.id)
        guard area.popup?.entry != entry.id else { return }
        openFromView(entry, inPopup: area.layout.pane(containing: entry.id) == nil)
    }

    func revealPlanInSidebar() { sidebarClose.unhide(SmartEntry.planID) }

    func openPlanStep(_ step: PlanStep, placement: LinkPlacement) { openPlanLink(.planStep(step), placement) }

    func openPlanFile(_ url: URL) { openPlanLink(entry(for: url, isDirectory: false), .popup) }

    func openPlanChat(_ id: SmartEntry.ID, placement: LinkPlacement) {
        if let chat = chats.session(id) { openPlanLink(chat.entry, placement) }
    }

    /// As a popup, a link stacks on the open one, so dismissing it returns to the plan.
    private func openPlanLink(_ entry: SmartEntry, _ placement: LinkPlacement) {
        switch placement {
        case .popup:
            if area.layout.pane(containing: entry.id) != nil {
                open(entry)
            } else if area.popup != nil {
                openFromView(entry, inPopup: true)
            } else {
                showPopup(entry)
            }
        case .pane: open(entry)
        case .split(let edge): open(entry, splitting: edge)
        }
    }

    func showPlanStep(_ step: PlanStep, replacing current: SmartEntry.ID) {
        let next = SmartEntry.planStep(step)
        if area.popup?.entry == current {
            if area.layout.pane(containing: next.id) != nil || area.popups.contains(where: { $0.entry == next.id }) {
                openPlanLink(next, .popup)
            } else {
                cards.rename(current, to: next.id)
                area.replaceTopPopup(next)
            }
        } else if let pane = area.layout.pane(containing: current) {
            if let existing = area.layout.pane(containing: next.id) {
                focus(existing)
            } else {
                area.open(next, at: .replace(pane))
            }
        } else {
            openPlanLink(next, .popup)
        }
    }

    func returnToPlan() {
        if let top = area.popup?.entry, SmartEntry.parsePlanStepID(top) != nil {
            if area.popups.dropLast().contains(where: { $0.entry == SmartEntry.planID }) { return closePopup() }
            if let pane = area.layout.pane(containing: SmartEntry.planID) {
                closePopup()
                return focus(pane)
            }
        }
        showPlan()
    }

    /// Like New Chat, with the message written but not sent.
    func startPlanChat(_ request: PlanChatRequest) {
        let chat = addChat(provider: request.provider, permission: request.permission, skills: request.skills, stepID: request.stepID)
        if let model = request.model { chats.update(chat.id) { $0.model = model } }
        for attachment in request.attachments { pin(attachment, to: chat.id) }
        chatText[chat.id] = request.prompt
        openFromView(chat.entry, inPopup: area.popup != nil)
    }

    // MARK: Changes

    /// iPad has no folder watcher. Keep the next plan operation from overwriting a saved edit.
    func reloadPlanAfterSave(_ url: URL) {
        guard let root = workspace?.root else { return }
        let event = DiskEvent(url: url)
        if event.url == FileNode.canonical(SettingsFile.workspaceURL(mainFolder: root))
            || PlanLocation.affectsDiscovery(workspace: root, events: [event])
            || plan.location.map({ PlanFolderWatcher.affects(planDirectory: $0.directory, events: [event]) }) == true {
            plan.reloadAll()
        }
    }

    func planStepsChanged() {
        let gone = area.shownEntries.filter { SmartEntry.parsePlanStepID($0) != nil && plan.stepEntry($0) == nil }
        guard !gone.isEmpty else { return }
        var area = self.area
        for id in gone { area.remove(id) }
        self.area = area
    }

    func planRecordedUndo() {}
    func planFolderChanged() { refreshGit() }

    /// Ends typing in the plan, so ⌘Z undoes the saved change instead of idle typing.
    func resignPlanTextFocus() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}
#endif
