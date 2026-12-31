import EditorCore
import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/// Where a link inside a view opens its entry.
public enum LinkPlacement: Equatable {
    /// Another blank or provisional pane in a split, otherwise a popup. From a popup, stacks on it.
    case automatic
    /// A popup, stacked on the open one if any. An entry already in a pane is focused there.
    case popup
    /// A pane, dismissing any popups.
    case pane
    /// A split on the given edge of the focused pane.
    case split(MainAreaLayout.Edge)

    /// For the click or Return being handled: ⌥ opens a pane, ⌘ a split to the right.
    @MainActor public static var forClick: LinkPlacement {
        #if canImport(AppKit)
        let flags = NSApp.currentEvent?.modifierFlags ?? []
        if flags.contains(.option) { return .pane }
        if flags.contains(.command) { return .split(.right) }
        #endif
        return .automatic
    }
}

/// A chat the plan starts: what it says, may do and is linked to.
public struct PlanChatRequest {
    /// Nil leaves the message to the person.
    public var prompt: String?
    public var attachments: [ChatAttachment] = []
    /// Nil uses the permission new chats start with.
    public var permission: AgentPermissionLevel?
    public var skills: [String] = []
    public var stepID: String?
    public var provider: ChatProvider?
    public var model: String?
}

/// A chat linked to a step, as the plan lists it.
public struct PlanStepChat: Equatable, Identifiable, Sendable {
    public let id: SmartEntry.ID
    public let stepID: String
    public let title: String
    public let isPast: Bool

    public static func linked(in chats: ChatSessions) -> [PlanStepChat] {
        chats.sessions.compactMap { chat in
            chat.stepID.map { PlanStepChat(id: chat.id, stepID: $0, title: chat.title, isPast: chat.isFinished) }
        }
    }
}

/// `plan.folder` as this workspace and the person's own settings have it.
public struct PlanFolderSettings {
    public var workspace: String?
    public var global: String
    /// `.pre/settings.json` can't be read, so nothing may be written to it.
    public var isMalformed: Bool

    public init(workspace: String?, global: String, isMalformed: Bool) {
        self.workspace = workspace
        self.global = global
        self.isMalformed = isMalformed
    }
}

/// What the plan needs from the window it is in: its folder, and opening entries and chats there.
@MainActor
public protocol PlanHost: AnyObject {
    /// The folder the plan belongs to; nil while the window has none.
    var planWorkspace: URL? { get }
    var planProjectName: String? { get }
    var planFolderSettings: PlanFolderSettings { get }
    var keepsPlanOutOfGit: Bool { get }
    var chats: ChatSessions { get }
    /// The step shown by the focused step popup or pane.
    var focusedPlanStepID: String? { get }
    var planModelScope: AgentModelCatalogScope { get }

    func setPlanFolder(_ folder: String?)
    func showPlan()
    func openPlanStep(_ step: PlanStep, placement: LinkPlacement)
    /// Shows `step` where the entry `current` is.
    func showPlanStep(_ step: PlanStep, replacing current: SmartEntry.ID)
    /// Goes from a step's own popup or pane to the Plan entry.
    func returnToPlan()
    func openPlanFile(_ url: URL)
    func openPlanChat(_ id: SmartEntry.ID, placement: LinkPlacement)
    func startPlanChat(_ request: PlanChatRequest)
    func refreshPlanModels() async

    /// Lists the Plan entry in the sidebar again if it was hidden.
    func revealPlanInSidebar()
    /// Steps may be gone, or the whole plan: close the entries that showed them.
    func planStepsChanged()
    /// The window's undo history, which the plan's changes join. Nil where the window asks the plan
    /// for its latest change instead, as the Mac's Edit menu does.
    var planUndoManager: UndoManager? { get }
    /// A change the person can undo was made.
    func planRecordedUndo()
    /// The plan changed in a folder Git tracks, or moved into or out of one.
    func planFolderChanged()
    func resignPlanTextFocus()
}

/// The project plan of one window: stored as one JSON file per item in the project's plan folder,
/// changed through typed `PlanOperation`s with in-memory undo, and shown by `PlanView`.
/// The Mac and iPad windows each own one and answer it as its `PlanHost`.
@MainActor
public final class PlanModel: ObservableObject {
    public weak var host: PlanHost?

    @Published public private(set) var document: PlanDocument?
    @Published public private(set) var location: ResolvedPlanLocation?
    @Published public private(set) var loadError: String?
    @Published public private(set) var proposals: [PlanProposal] = []
    /// Counts changes to the plan, for views that show something derived from it.
    @Published public private(set) var revision = 0
    @Published public var section: PlanPaneSection = .steps
    @Published public var selectedStepID: String?
    /// The step whose title takes the keyboard once its details show.
    @Published var stepIDToFocus: String?
    /// Whether a pane too narrow for the steps and a step's details side by side shows the details.
    @Published var isDetailOpen = false
    @Published var goalFocusRequest = 0
    @Published var emptyGoalDraft = ""
    @Published public var stepChats: [PlanStepChat] = []

    // Dialogs, shown by `PlanDialogs`.
    @Published var alert: PlanAlert?
    @Published var isConfirmingDelete = false
    @Published var isMoving = false
    @Published var moveDestination = ""
    @Published var filePicker: FilePicker?

    public private(set) var store: PlanStore?
    private var watcher: PlanFolderWatcher?
    private var proposalWatcher: PlanFolderWatcher?

    struct PlanAlert: Equatable {
        let title: String
        let message: String
    }

    enum FilePicker: Equatable {
        case doc(linkedStepID: String?)
        case destination
    }

    public init() {}

    private var workspace: URL? { host?.planWorkspace }

    // MARK: Loading

    /// Points the store and its watchers at the resolved plan folder: workspace `plan.folder`,
    /// `.pre-plan`, a standard committed folder, global `plan.folder`, then `.pre/plan/`.
    private func syncLocation() {
        guard let host, let workspace else {
            stop()
            return
        }
        let settings = host.planFolderSettings
        let resolved: ResolvedPlanLocation
        do {
            resolved = try PlanLocation.resolve(for: workspace, configuredFolder: settings.workspace,
                                                defaultFolder: settings.global, readWorkspaceSettings: false)
        } catch {
            watcher?.stop()
            watcher = nil
            store = nil
            location = nil
            loadError = error.localizedDescription
            clear()
            return
        }
        if location != resolved { location = resolved }
        if let store, store.planDirectory.path == resolved.directory.path, store.location == resolved {
            store.keepOutOfGit = host.keepsPlanOutOfGit
            return
        }
        stopWatching()
        if store != nil { forgetUndo() }
        store = PlanStore(planDirectory: resolved.directory, preFolderMain: resolved.preFolderMain, workspace: workspace,
                          location: resolved, keepOutOfGit: host.keepsPlanOutOfGit)
        watcher = PlanFolderWatcher(planDirectory: resolved.directory) { [weak self] in self?.reload() }
        proposalWatcher = PlanFolderWatcher(
            planDirectory: PlanProposalStore(workspace: workspace, planLocation: resolved).directory
        ) { [weak self] in self?.reloadProposals() }
        reloadProposals()
    }

    /// Stops following the plan's folder, until it is next read from another place.
    public func stopWatching() {
        watcher?.stop()
        watcher = nil
        proposalWatcher?.stop()
        proposalWatcher = nil
    }

    /// The window closed its folder, or is about to open another.
    public func stop() {
        stopWatching()
        if store != nil { forgetUndo() }
        store = nil
        if location != nil { location = nil }
        if !proposals.isEmpty { proposals = [] }
        loadError = nil
        clear()
    }

    /// Reads the plan folder. When it's gone, the plan clears and its entry shows the empty state.
    public func reload() {
        syncLocation()
        guard let store else { return }
        let couldUndo = store.canUndo || store.canRedo
        do {
            _ = try store.reload()
            if loadError != nil { loadError = nil }
        } catch {
            loadError = error.localizedDescription
            return
        }
        if couldUndo, !store.canUndo, !store.canRedo { forgetUndo() }
        guard store.document != document else { return }
        if let loaded = store.document {
            document = loaded
            syncSelection()
            revision += 1
        } else {
            clear()
        }
    }

    /// Reads the plan and its proposals, where nothing watches their folders.
    public func reloadAll() {
        reload()
        reloadProposals()
    }

    private func clear() {
        guard document != nil || selectedStepID != nil else { return }
        withAnimation(Motion.spring) {
            document = nil
            selectedStepID = nil
        }
        host?.planStepsChanged()
        revision += 1
    }

    private func syncSelection() {
        host?.planStepsChanged()
        guard let document else {
            selectedStepID = nil
            return
        }
        if let selectedStepID, activeStep(selectedStepID) != nil { return }
        isDetailOpen = false
        selectedStepID = document.nextStep?.id ?? document.activeSteps.first?.id
    }

    /// Shows what the store holds after a change.
    private func showStore(animated: Bool = true) {
        let update = {
            self.document = self.store?.document
            self.syncSelection()
        }
        if animated {
            withAnimation(Motion.spring, update)
        } else {
            withTransaction(Transaction(animation: nil), update)
        }
        host?.revealPlanInSidebar()
        revision += 1
        if location?.isCommitted == true { host?.planFolderChanged() }
    }

    // MARK: Lookup

    public func activeStep(_ id: String) -> PlanStep? {
        document?.step(id: id).flatMap { $0.archived ? nil : $0 }
    }

    /// The entry of an active step's own popup or pane, from its `plan-step:` ID.
    public func stepEntry(_ id: SmartEntry.ID) -> SmartEntry? {
        SmartEntry.parsePlanStepID(id).flatMap(activeStep).map(SmartEntry.planStep)
    }

    /// The step commands act on: the focused step popup's or pane's, else the selected one.
    public var activeStepID: String? {
        if let focused = host?.focusedPlanStepID, activeStep(focused) != nil { return focused }
        return selectedStepID
    }

    public func chats(forStep stepID: String) -> [PlanStepChat] {
        stepChats.filter { $0.stepID == stepID }
    }

    public var undoTitle: String? { store?.undoActionTitle.map { "Undo " + $0 } }
    public var redoTitle: String? { store?.redoActionTitle.map { "Redo " + $0 } }

    // MARK: Changing the plan

    @discardableResult
    public func apply(_ operation: PlanOperation, resignFocus: Bool = false) -> Bool {
        apply([operation], label: operation.actionTitle, resignFocus: resignFocus)
    }

    /// Applies `operations` as one undoable change.
    @discardableResult
    public func apply(_ operations: [PlanOperation], label: String, resignFocus: Bool = false, animated: Bool = true) -> Bool {
        guard !operations.isEmpty else { return false }
        syncLocation()
        guard let store else { return false }
        do {
            let mutation = try store.apply(operations, label: label, actor: .human)
            loadError = nil
            if mutation.didChange {
                if resignFocus { host?.resignPlanTextFocus() }
                recordUndo()
                showStore(animated: animated)
            }
            return true
        } catch {
            show(error, title: "Couldn’t Update the Plan")
            return false
        }
    }

    /// Saves text typed into the plan. An item deleted meanwhile takes its unsaved text with it.
    func commit(_ operation: PlanOperation) {
        syncLocation()
        do {
            guard let mutation = try store?.apply([operation], label: operation.actionTitle, actor: .human), mutation.didChange else { return }
            recordUndo()
            showStore()
        } catch PlanStoreError.itemNotFound {
        } catch PlanStoreError.noPlan {
        } catch {
            show(error, title: "Couldn’t Update the Plan")
        }
    }

    public func undo() {
        guard let store, store.canUndo else { return }
        do {
            guard try store.undo() != nil else { return }
            host?.resignPlanTextFocus()
            recordRedo()
            showStore()
        } catch {
            show(error, title: "Couldn’t Undo Plan Change")
        }
    }

    public func redo() {
        guard let store, store.canRedo else { return }
        do {
            guard try store.redo() != nil else { return }
            host?.resignPlanTextFocus()
            recordUndo()
            showStore()
        } catch {
            show(error, title: "Couldn’t Redo Plan Change")
        }
    }

    /// Undo and Redo from the plan's own buttons go through the window's history when the plan's
    /// change is the latest there, so ⌘Z continues from the same place.
    func undoFromButton() {
        if let manager = host?.planUndoManager, manager.canUndo, manager.undoActionName == store?.undoActionTitle {
            manager.undo()
        } else {
            undo()
        }
    }

    func redoFromButton() {
        if let manager = host?.planUndoManager, manager.canRedo, manager.redoActionName == store?.redoActionTitle {
            manager.redo()
        } else {
            redo()
        }
    }

    private func recordUndo() {
        host?.planRecordedUndo()
        guard let manager = host?.planUndoManager else { return }
        manager.registerUndo(withTarget: self) { plan in MainActor.assumeIsolated { plan.undo() } }
        if let title = store?.undoActionTitle { manager.setActionName(title) }
    }

    private func recordRedo() {
        guard let manager = host?.planUndoManager else { return }
        guard manager.isUndoing else { return manager.removeAllActions(withTarget: self) }
        manager.registerUndo(withTarget: self) { plan in MainActor.assumeIsolated { plan.redo() } }
    }

    private func forgetUndo() {
        host?.planUndoManager?.removeAllActions(withTarget: self)
    }

    func show(_ error: Error, title: String) {
        alert = PlanAlert(title: title, message: error.localizedDescription)
    }

    // MARK: Commands

    public var commandContext: PlanCommandContext {
        PlanCommandContext(hasMainFolder: workspace != nil, document: document, selectedStepID: activeStepID)
    }

    /// Plan commands in the order the menus show them, one array per group.
    public static let menuGroups: [[EditorCommand]] = [
        [.showPlan, .newPlan, .draftPlanWithAgent],
        [.addPlanStep, .movePlanStepUp, .movePlanStepDown],
        statusCommands,
        [.startPlanStepInChat, .deletePlanStep, .archiveDonePlanSteps],
        [.addPlanDoc, .addPlanDecision, .addPlanQuestion, .addPlanLogEntry],
        [.revisePlanInChat, .movePlanFolder, .archivePlan, .deletePlan]
    ]
    public static let statusCommands: [EditorCommand] = [
        .markPlanStepTodo, .markPlanStepStarted, .markPlanStepBlocked, .markPlanStepDone, .markPlanStepDeferred
    ]

    /// Runs a plan command as its menu item does. False when it isn't one, or isn't available.
    @discardableResult
    public func perform(_ command: EditorCommand) -> Bool {
        guard commandContext.allows(command) else { return false }
        switch command {
        case .showPlan: host?.showPlan()
        case .newPlan: createFromCommand()
        case .draftPlanWithAgent: draftWithAgent()
        case .addPlanStep: addStep()
        case .deletePlanStep: withActiveStep { apply(.deleteStep(id: $0), resignFocus: true) }
        case .movePlanStepUp: withActiveStep { move($0, up: true) }
        case .movePlanStepDown: withActiveStep { move($0, up: false) }
        case .markPlanStepTodo: withActiveStep { setStatus(.todo, of: $0) }
        case .markPlanStepStarted: withActiveStep { setStatus(.started, of: $0) }
        case .markPlanStepBlocked: withActiveStep { setStatus(.blocked, of: $0) }
        case .markPlanStepDone: withActiveStep { setStatus(.done, of: $0) }
        case .markPlanStepDeferred: withActiveStep { setStatus(.deferred, of: $0) }
        case .startPlanStepInChat: withActiveStep { startInChat($0) }
        case .archiveDonePlanSteps: apply(.archiveDoneSteps, resignFocus: true)
        case .addPlanDoc: filePicker = .doc(linkedStepID: nil)
        case .addPlanDecision: addDecision()
        case .addPlanQuestion: addQuestion()
        case .addPlanLogEntry: addLogEntry()
        case .revisePlanInChat: reviseInChat()
        case .movePlanFolder: beginMoving()
        case .archivePlan: archive()
        case .deletePlan: isConfirmingDelete = true
        default: return false
        }
        return true
    }

    private func withActiveStep(_ action: (String) -> Void) {
        if let activeStepID { action(activeStepID) }
    }

    @discardableResult
    func create(goal: String) -> Bool {
        syncLocation()
        guard let store else { return false }
        let typed = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let created = try store.createPlan(goal: typed.isEmpty ? host?.planProjectName ?? "Project Plan" : typed,
                                               intent: "", actor: .human)
            loadError = nil
            emptyGoalDraft = ""
            withAnimation(Motion.spring) {
                document = created
                section = .steps
                selectedStepID = nil
            }
            host?.revealPlanInSidebar()
            revision += 1
            if location?.isCommitted == true { host?.planFolderChanged() }
            return true
        } catch {
            show(error, title: "Couldn’t Create the Plan")
            return false
        }
    }

    private func createFromCommand() {
        host?.showPlan()
        let isUnnamed = emptyGoalDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if create(goal: emptyGoalDraft), isUnnamed { goalFocusRequest += 1 }
    }

    /// A read-only chat with the `plan` skill. The agent proposes into an existing plan, so this
    /// starts one from the goal field or the folder's name.
    private func draftWithAgent() {
        if document == nil, !create(goal: emptyGoalDraft) { return }
        host?.startPlanChat(PlanChatRequest(
            prompt: "Help me draft the project plan for this workspace. Ask clarifying questions if needed, then propose the goal, initial steps with completion checks, and any key decisions or open questions.",
            permission: .plan, skills: ["plan"]))
    }

    /// The same chat with the plan's current summary attached.
    private func reviseInChat() {
        guard let document else { return }
        host?.startPlanChat(PlanChatRequest(attachments: [ChatAttachment(kind: .pane, title: "Plan", text: document.summaryText)],
                                            permission: .plan, skills: ["plan"]))
    }

    private func addStep() {
        guard let document else { return }
        host?.showPlan()
        let id = PlanStepOrdering.nextSuggestedStepID(in: document)
        guard apply(.addStep(id: id, title: "New Step")) else { return }
        section = .steps
        selectedStepID = id
        stepIDToFocus = id
        isDetailOpen = true
    }

    func move(_ stepID: String, up: Bool) {
        guard let document, let operation = up ? PlanStepOrdering.moveUpOperation(stepID: stepID, in: document)
            : PlanStepOrdering.moveDownOperation(stepID: stepID, in: document) else { return }
        apply(operation, resignFocus: true)
    }

    /// Drops a step into `group`, before another step or at the end.
    @discardableResult
    func drop(_ stepID: String, into group: PlanDocument.StepGroup, before target: String?, animated: Bool = true) -> Bool {
        guard let document else { return false }
        return apply(PlanStepOrdering.moveOperations(moving: stepID, toGroup: group, before: target, in: document),
                     label: "Move Step", resignFocus: true, animated: animated)
    }

    func setStatus(_ status: PlanStep.Status, of stepID: String) {
        apply(.setStepStatus(id: stepID, status: status), resignFocus: true)
    }

    /// Marks a waiting step started and opens a chat linked to it. The prompt is short: the agent
    /// reads the step itself through the plan tools.
    func startInChat(_ stepID: String, provider: ChatProvider? = nil, model: String? = nil) {
        guard let step = activeStep(stepID) else { return }
        if step.status == .todo { setStatus(.started, of: stepID) }
        guard let prompt = document?.delegationPrompt(forStepID: stepID) else { return }
        host?.startPlanChat(PlanChatRequest(prompt: prompt, stepID: stepID, provider: provider, model: model))
    }

    func clearNext() {
        apply(.setCurrentState(next: ""), resignFocus: true)
    }

    func completeHumanCheck(at index: Int) {
        guard var checks = document?.currentState.needsHumanCheck, checks.indices.contains(index) else { return }
        checks.remove(at: index)
        apply(.setCurrentState(needsHumanCheck: checks), resignFocus: true)
    }

    private func addDecision() {
        guard let document else { return }
        host?.showPlan()
        let id = PlanStepOrdering.slugID(from: "", prefix: "dec", existing: document.decisions.map(\.id))
        if apply(.addDecision(id: id, title: "New Decision", body: "", status: .proposed,
                              date: PlanJSON.isoCalendarDate(Date()), stepIDs: [])) { section = .decisions }
    }

    private func addQuestion() {
        guard let document else { return }
        host?.showPlan()
        let id = PlanStepOrdering.slugID(from: "", prefix: "q", existing: document.openQuestions.map(\.id))
        if apply(.addOpenQuestion(id: id, question: "New Open Question", notes: "", stepIDs: [])) { section = .decisions }
    }

    private func addLogEntry() {
        guard let document else { return }
        host?.showPlan()
        let today = PlanJSON.isoCalendarDate(Date())
        let id = PlanStepOrdering.slugID(from: today, prefix: "log", existing: document.logEntries.map(\.id))
        if apply(.addLogEntry(id: id, title: "Progress Note", date: today, stepIDs: [], body: "")) { section = .log }
    }

    // MARK: Docs

    /// Links a file in the workspace to the plan, or to one step.
    @discardableResult
    func addDoc(path: String, linkedStepID: String? = nil) -> Bool {
        guard let document else { return false }
        let normalized: String
        do {
            normalized = try PlanLocation.normalizedDocPath(path)
        } catch {
            show(error, title: "Couldn’t Link Document")
            return false
        }
        if let existing = document.docs.first(where: { $0.path.caseInsensitiveCompare(normalized) == .orderedSame }) {
            var operations: [PlanOperation] = existing.archived ? [.setDocArchived(id: existing.id, archived: false)] : []
            if let linkedStepID, !existing.stepIDs.contains(linkedStepID) {
                operations.append(.updateDoc(id: existing.id, stepIDs: existing.stepIDs + [linkedStepID]))
            }
            if linkedStepID == nil { section = .docs }
            return operations.isEmpty || apply(operations, label: "Link Doc", resignFocus: true)
        }
        let id = PlanStepOrdering.slugID(from: normalized, prefix: "doc", existing: document.docs.map(\.id))
        guard apply(.addDoc(id: id, path: normalized, title: nil, note: "", stepIDs: linkedStepID.map { [$0] } ?? []),
                    resignFocus: true) else { return false }
        if linkedStepID == nil {
            host?.showPlan()
            section = .docs
        }
        return true
    }

    func chooseDoc(linkedStepID: String) {
        filePicker = .doc(linkedStepID: linkedStepID)
    }

    func toggle(_ doc: PlanDoc, linkedToStep stepID: String) {
        apply(.updateDoc(id: doc.id, stepIDs: doc.stepIDs.contains(stepID) ? doc.stepIDs.filter { $0 != stepID } : doc.stepIDs + [stepID]),
              resignFocus: true)
    }

    func url(of doc: PlanDoc) -> URL? {
        workspace?.appending(path: doc.path, directoryHint: .notDirectory)
    }

    func exists(_ doc: PlanDoc) -> Bool {
        url(of: doc).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    func open(_ doc: PlanDoc) {
        guard let url = url(of: doc) else { return }
        guard exists(doc) else {
            alert = PlanAlert(title: "Document Not Found", message: "“\(doc.path)” isn’t in \(host?.planProjectName ?? "this project").")
            return
        }
        host?.openPlanFile(url)
    }

    // MARK: Opening steps

    func open(_ stepID: String, placement: LinkPlacement) {
        guard let step = activeStep(stepID) else { return }
        selectedStepID = stepID
        host?.openPlanStep(step, placement: placement)
    }

    /// Goes to another step in a step's own popup or pane.
    func show(_ stepID: String, replacing current: SmartEntry.ID) {
        guard let step = activeStep(stepID) else { return }
        selectedStepID = stepID
        guard SmartEntry.planStepID(stepID) != current else { return }
        host?.showPlanStep(step, replacing: current)
    }

    // MARK: Moving, archiving and deleting

    public func beginMoving() {
        syncLocation()
        guard let location, document != nil else { return }
        guard host?.planFolderSettings.isMalformed != true else {
            alert = PlanAlert(title: "Fix Workspace Settings First",
                              message: "This project’s .pre/settings.json has a syntax error. Fix it before moving the plan folder.")
            return
        }
        moveDestination = location.isCommitted ? PlanLocation.defaultRelativePath : "docs/plan"
        isMoving = true
    }

    var moveMessage: String {
        guard let location else { return "" }
        let current = "Currently in \(location.relativePath)/ (\(location.isCommitted ? "committed" : "local")). "
        return current + (location.isCommitted
            ? "Enter .pre/plan to move it back to local storage, or another folder in this project."
            : "Enter a folder in this project, such as docs/plan, to commit the plan with Git.")
            + " Proposals and chat links stay local in .pre/."
    }

    func move(to path: String) {
        syncLocation()
        guard let host, let workspace, let location, document != nil else { return }
        let result: PlanMoveResult
        do {
            result = try PlanStore.movePlan(workspace: workspace, from: location, toRelativePath: path,
                                            keepOutOfGit: host.keepsPlanOutOfGit)
        } catch {
            show(error, title: "Couldn’t Move the Plan")
            return
        }
        let settings = host.planFolderSettings
        let isDefault = result.to.relativePath == PlanLocation.defaultRelativePath
        let followsGlobal = settings.global.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // A committed plan is found through its folder or the committed `.pre-plan` pointer. Pinning it
        // in the workspace's settings would keep its location across Git branch switches.
        if result.to.isCommitted || (isDefault && followsGlobal) {
            if settings.workspace != nil { host.setPlanFolder(nil) }
        } else {
            host.setPlanFolder(result.to.relativePath)
        }
        reload()
        host.planFolderChanged()
    }

    /// Moves the plan's files into `.pre/plan-archive/<date-slug>/` beside a generated `PLAN.md`.
    private func archive() {
        removePlan(failure: "Couldn’t Archive the Plan") { _ = try $0.archivePlan() }
    }

    func delete() {
        removePlan(failure: "Couldn’t Delete the Plan") { try $0.deletePlan() }
    }

    private func removePlan(failure: String, _ remove: (PlanStore) throws -> Void) {
        syncLocation()
        guard let store, document != nil else { return }
        let wasCommitted = location?.isCommitted == true
        do {
            try remove(store)
        } catch {
            show(error, title: failure)
            return
        }
        forgetUndo()
        clear()
        if wasCommitted { host?.planFolderChanged() }
    }

    var deleteMessage: String {
        guard let document else { return "" }
        let folder = location?.relativePath ?? PlanLocation.defaultRelativePath
        return "“\(document.overview.goal)” and its \(document.steps.count) steps will be removed from \(folder)/. Chats about it stay."
    }

    /// What the file picker chose: a doc to link or the folder to move the plan to.
    func picked(_ url: URL, for picker: FilePicker) {
        guard let workspace else { return }
        // The picker may name the same place through a link such as /private/var.
        guard let path = FileNode.relativePath(of: FileNode.canonical(url), from: FileNode.canonical(workspace)) else {
            alert = picker == .destination
                ? PlanAlert(title: "Choose a Folder Inside This Project", message: "The plan folder must be inside “\(host?.planProjectName ?? workspace.lastPathComponent)”.")
                : PlanAlert(title: "Choose a File Inside This Project", message: "Linked docs must be inside “\(host?.planProjectName ?? workspace.lastPathComponent)”.")
            return
        }
        switch picker {
        case .doc(let stepID): addDoc(path: path, linkedStepID: stepID)
        case .destination: move(to: path)
        }
    }

    // MARK: Agent proposals

    /// Proposals still waiting for an answer, optionally from one chat.
    public func pendingProposals(chatID: SmartEntry.ID? = nil) -> [PlanProposal] {
        proposals.filter { !$0.isSettled && (chatID == nil || $0.chatID == chatID) }
    }

    /// Re-reads the proposals after the plan tools write one or the person answers one.
    public func reloadProposals() {
        guard let workspace, let chats = host?.chats else { return }
        let inbox = PlanProposalStore(workspace: workspace, planLocation: location)
        let loaded = inbox.loadAll().map { proposal in
            // Anchor a new proposal after its chat's latest message, where the agent made it.
            guard proposal.afterMessageID == nil, !proposal.isSettled, let chatID = proposal.chatID,
                  let anchor = chats.session(chatID)?.messages.last?.id else { return proposal }
            var anchored = proposal
            anchored.afterMessageID = anchor
            try? inbox.save(anchored)
            return anchored
        }
        if loaded != proposals {
            withAnimation(Motion.spring) { proposals = loaded }
        }
    }

    /// Accepts or rejects one proposed change, or all that are pending, in order.
    func answer(_ proposalID: String, item: Int?, accept: Bool) {
        guard let proposal = proposals.first(where: { $0.id == proposalID }) else { return }
        for pending in proposal.pendingItems where item == nil || pending.id == item {
            answer(proposalID, item: pending.id, accept: accept)
        }
    }

    private func answer(_ proposalID: String, item: Int, accept: Bool) {
        syncLocation()
        guard let workspace, let store, let proposal = proposals.first(where: { $0.id == proposalID }) else { return }
        let inbox = PlanProposalStore(workspace: workspace, planLocation: location)
        do {
            if accept {
                let updated = try inbox.accept(item, of: proposal, in: store)
                if updated.items.first(where: { $0.id == item })?.state == .accepted {
                    host?.resignPlanTextFocus()
                    recordUndo()
                    showStore()
                }
            } else {
                try inbox.reject(item, of: proposal)
            }
        } catch {
            show(error, title: accept ? "Couldn’t Accept the Change" : "Couldn’t Reject the Change")
        }
        reloadProposals()
    }

    // MARK: Finishing a step from its chat

    /// The step a finished turn of a step-linked chat could mark done, while nothing from that
    /// chat waits for an answer.
    public func stepToMarkDone(in session: ChatSession) -> PlanStep? {
        guard let stepID = session.stepID, !session.isRunning, session.queue.isEmpty, session.provider.agentProvider != nil,
              session.messages.last(where: { $0.role.isConversation })?.role == .assistant,
              let step = document?.step(id: stepID), step.status != .done,
              pendingProposals(chatID: session.id).isEmpty else { return nil }
        return step
    }

    /// Asks the chat's agent to propose marking its step done, with a log entry.
    public static func proposeDoneMessage(for step: PlanStep, permission: AgentPermissionLevel, skills: [String]) -> ChatDraft {
        ChatDraft(
            text: """
                If step \(step.id) is finished, use the plan_submit tool to propose marking it done \
                (setStepStatus with status done) and a log entry (addLogEntry with stepIDs ["\(step.id)"]) \
                saying what changed, how it was verified, and anything a person still needs to check. \
                If it isn't finished, say what's left instead. Make no other changes.
                """,
            displayText: "Asked to check step \(step.id) and propose",
            permission: permission, skills: skills)
    }
}
