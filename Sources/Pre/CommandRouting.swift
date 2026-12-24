import AppKit
import EditorCore
import PreWorkspaceUI
import SwiftUI

/// A window command has the same handler and availability in menus and unified search.
@MainActor
func windowCommandButton(_ command: EditorCommand, _ window: WorkspaceWindowModel?) -> some View {
    Button(command.descriptor.title) { _ = window?.perform(command) }
        .commandShortcut(command, window?.commands ?? CommandRegistry())
        .disabled(window?.available(command, entry: window?.selectedEntry) != true)
}

extension WorkspaceWindowModel {
    func run(_ command: GitFileCommand, path: String, group: String) {
        guard let git, GitFileCommand.available(in: group, canTrashUntracked: git.canTrashUntracked).contains(command),
              let change = git.changes(in: group).first(where: { $0.path == path }) else { return }
        switch command {
        case .stage, .markResolved: stage([change])
        case .unstage: unstage([change])
        case .discard: discard([change])
        }
    }

    private var activeConflictNavigator: ConflictNavigator? {
        guard let id = area.activeEntry, let entry = entry(id: id) else { return nil }
        if entry.kind == .diff, entry.detail == "Conflicts", let root = git?.root {
            return existingBuffer(for: .file(root.appendingPathComponent(entry.title), relativeTo: mainFolder))?.conflictNavigator
        }
        guard entry.kind == .file, let buffer = existingBuffer(for: entry),
              buffer.textView?.window != nil else { return nil }
        return buffer.conflictNavigator
    }

    func available(_ command: EditorCommand, entry: SmartEntry?, terminalFocused: Bool? = nil) -> Bool {
        switch command {
        case .openEntry, .peekEntry, .openRight, .openLeft, .openAbove, .openBelow, .closeEntry:
            return entry != nil
        case .togglePin: return entry.map(canTogglePin) ?? false
        case .splitRight, .splitLeft, .splitAbove, .splitBelow: return true
        case .resetSplitSizes: return !layout.splitFractions.isEmpty
        case .newFile: return true
        case .newFolder: return canCreateNewItem
        case .renameFile: return canRenameTargetFileItem
        case .duplicateFile, .moveToTrash: return canMutateTargetFileItem
        case .openContainingFolder: return canOpenContainingFolderTarget
        case .revealInFinder: return canRevealTargetInFinder
        case .openFolder: return chooseMainFolder != nil
        case .addReference, .newTerminal, .newTerminalWithOptions, .showTerminal, .findInFiles, .showHistory, .editWorkspaceTasks, .createExampleTasks:
            return mainFolder != nil
        case .clearTerminal, .clearTerminalScrollback: return terminalFocused ?? (focusedTerminal != nil)
        case .compare: return comparisonEntry != nil
        case .restoreDefaultEntries: return canRestoreDefaultEntries
        case .expandPopup: return area.popup != nil
        case .close: return area.popup != nil || layout.focusedPane.map { !layout.isBlank($0) || layout.slots.count > 1 } == true
        case .closeSplit: return layout.focusedPane != nil && layout.slots.count > 1
        case .reopenClosedPane: return canReopenClosedPane
        case .closeOtherPanes: return layout.focusedPane != nil && layout.slots.count > 1
        case .previousCursorPosition: return canGoToPreviousCursorPosition
        case .nextCursorPosition: return canGoToNextCursorPosition
        case .toggleComment: return activeEditorBuffer?.canToggleComment == true
        case .pasteAndMatchStyle: return (window?.firstResponder as? NSTextView)?.isEditable == true
        case .find, .findNext, .findPrevious: return activeFindController != nil
        case .findSelection: return activeFindController?.supportsUseSelectionForFind == true
        case .previousConflict, .nextConflict: return activeConflictNavigator?.regions.isEmpty == false
        case .previousPrompt, .nextPrompt: return activeChatNavigator != nil
        case .toggleVoiceMode:
            return (settings.bool(for: .agentVoiceEnabled) && activeChatID != nil) || chatVoice.phase.isActive
        case .toggleVoiceMute: return chatVoice.phase.isActive
        case .goToLine, .findAndReplace,
             .indent, .outdent, .toggleWordWrap: return activeEditorBuffer != nil
        case .togglePreview: return canTogglePreview
        case .zoomIn, .zoomOut, .resetZoom: return activePreviewZoomTarget != nil
        case .nextUnread: return nextUnreadEntry != nil
        case .openItem, .settings, .userGuide, .quickStart, .save, .saveAll, .closeWindow, .home, .unifiedInput,
             .undo, .redo, .newChat, .showProblems, .configureTasks, .editGlobalTasks: return true
        case .stageAll, .unstageAll, .fetch, .pull, .push, .newBranch, .showWorktrees, .newWorktree, .openMainCheckout, .showGitHub:
            guard let git else { return false }
            return GitCommandContext(status: git.status, hasRemotes: !git.remotes.isEmpty,
                                     canPush: git.pushArguments != nil, remoteBusy: remoteAction != nil,
                                     isLinkedWorktree: git.mainCheckout != nil).allows(command)
        case .showPlan, .newPlan, .draftPlanWithAgent, .addPlanStep, .deletePlanStep,
             .movePlanStepUp, .movePlanStepDown,
             .markPlanStepTodo, .markPlanStepStarted, .markPlanStepBlocked,
             .markPlanStepDone, .markPlanStepDeferred,
             .startPlanStepInChat, .archiveDonePlanSteps,
             .addPlanDoc, .addPlanDecision, .addPlanQuestion, .addPlanLogEntry,
             .revisePlanInChat, .movePlanFolder, .archivePlan, .deletePlan:
            return planCommandContext.allows(command)
        }
    }

    func runContextCommand(_ command: EditorCommand, entry: SmartEntry?, asPopup: Bool? = nil) {
        guard available(command, entry: entry) else { return }
        switch command {
        case .openEntry, .openRight, .openLeft, .openAbove, .openBelow:
            if let entry { openSidebarCommand(entry, command.splitEdge) }
        case .closeEntry: if let entry { closeFromSidebar(entry, bySwipe: false) }
        case .togglePin: if let entry { _ = dismissRevealedClose(); togglePin(entry) }
        case .peekEntry: if let entry { presentPopup(entry) }
        case .newFile: newUntitledFile(asPopup: asPopup)
        case .newFolder: promptNewFolder()
        case .renameFile: promptRename()
        case .duplicateFile: _ = duplicateItem()
        case .moveToTrash: requestMoveToTrash()
        case .openContainingFolder: openContainingFolder()
        case .revealInFinder: revealInFinder()
        case .stageAll: if let git { stage(git.changes(in: "Unstaged") + git.changes(in: "Untracked")) }
        case .unstageAll: if let git { unstage(git.changes(in: "Staged")) }
        case .fetch: fetch()
        case .pull: pull()
        case .push: push()
        case .newBranch: newBranch()
        case .showWorktrees: showWorktrees(asPopup: asPopup)
        case .showGitHub: showGitHub(asPopup: asPopup)
        case .newWorktree: beginNewWorktree(asPopup: asPopup)
        case .openMainCheckout: openMainCheckout()
        default: break
        }
    }
}

struct ContextCommands: Commands {
    @ObservedObject var registry: WorkspaceRegistry
    @Environment(\.openWindow) private var openWindow
    @FocusedObject private var window: WorkspaceWindowModel?

    var body: some Commands {
        CommandMenu("Workspace") {
            Button(EditorCommand.openFolder.descriptor.title) {
                registry.chooseFolder(from: window, openWindow: openWindow)
            }
            .commandShortcut(.openFolder, window?.commands ?? CommandRegistry())
            windowCommandButton(.addReference, window)
            Divider()
            windowCommandButton(.newChat, window)
            windowCommandButton(.toggleVoiceMode, window)
            windowCommandButton(.toggleVoiceMute, window)
            Divider()
            RunOnMenu(window: window)
            Divider()
            windowCommandButton(.newTerminal, window)
            windowCommandButton(.newTerminalWithOptions, window)
            windowCommandButton(.showTerminal, window)
            Divider()
            TasksMenu(window: window)
            PlanMenu(window: window)
            windowCommandButton(.showProblems, window)
        }
        CommandMenu("Git") {
            windowCommandButton(.compare, window)
            Divider()
            contextButtons([.stageAll, .unstageAll], window)
            Divider()
            contextButtons([.fetch, .pull, .push], window)
            Divider()
            contextButtons([.newBranch, .showWorktrees, .newWorktree, .openMainCheckout], window)
            Divider()
            contextButtons([.showGitHub], window)
        }
    }
}

@MainActor @ViewBuilder
func contextButtons(_ commands: [EditorCommand], _ window: WorkspaceWindowModel?) -> some View {
    if let window {
        ForEach(commands, id: \.self) { ContextButton(command: $0, window: window) }
    } else {
        ForEach(commands, id: \.self) { Button($0.descriptor.title) {}.disabled(true) }
    }
}

/// Observes the window itself: a menu doesn't update the rows of a `ForEach` whose list stays the
/// same, so they would keep the state from before the repository loaded.
private struct ContextButton: View {
    let command: EditorCommand
    @ObservedObject var window: WorkspaceWindowModel

    var body: some View {
        Button(command.descriptor.title) { window.runContextCommand(command, entry: window.selectedEntry) }
            .commandShortcut(command, window.commands)
            .disabled(!window.available(command, entry: window.selectedEntry))
    }
}

extension EditorCommand {
    var splitEdge: MainAreaLayout.Edge? {
        switch self {
        case .openRight: .right
        case .openLeft: .left
        case .openAbove: .top
        case .openBelow: .bottom
        default: nil
        }
    }
}

extension WorkspaceWindowModel {
    /// Runs a command as its menu item does, for keybindings the menu doesn't answer to (a
    /// command's second binding or a popup binding). SwiftUI menu items can't be triggered from AppKit.
    @discardableResult
    func perform(_ command: EditorCommand, asPopup: Bool? = nil) -> Bool {
        guard available(command, entry: selectedEntry) else { return false }
        let buffer = activeEditorBuffer
        switch command {
        case .userGuide: showGuide(asPopup: asPopup)
        case .quickStart: showQuickStart(asPopup: asPopup)
        case .settings: showSettings(asPopup: asPopup)
        case .addReference: WorkspaceRegistry.shared.chooseReferences(for: self)
        case .newTerminal: newTerminal(asPopup: asPopup)
        case .newTerminalWithOptions: showTerminalOptions()
        case .newChat: newChat(asPopup: asPopup)
        case .toggleVoiceMode:
            if let id = activeChatID {
                chatVoice.toggle(for: id)
            } else if chatVoice.phase.isActive {
                chatVoice.stop()
            } else {
                return false
            }
        case .toggleVoiceMute:
            guard chatVoice.phase.isActive else { return false }
            chatVoice.toggleMute()
        case .showTerminal: guard mainFolder != nil else { return false }; showTerminal(asPopup: asPopup)
        case .clearTerminal: guard let terminal = focusedTerminal else { return false }; terminal.clearScreen()
        case .clearTerminalScrollback: guard let terminal = focusedTerminal else { return false }; terminal.clearScrollback()
        case .showProblems: showProblems(asPopup: asPopup)
        case .showHistory: guard mainFolder != nil else { return false }; showHistory(asPopup: asPopup)
        case .nextUnread: openNextUnread(asPopup: asPopup)
        case .configureTasks: showTasksEditor(asPopup: asPopup)
        case .editWorkspaceTasks: guard mainFolder != nil else { return false }; editWorkspaceTasks()
        case .editGlobalTasks: editGlobalTasks()
        case .createExampleTasks: guard mainFolder != nil else { return false }; createExampleTasks()
        case .showPlan: showPlan(asPopup: asPopup)
        case .newPlan: createPlanFromCommand()
        case .draftPlanWithAgent: draftPlanWithAgent()
        case .addPlanStep: addPlanStepFromCommand()
        case .deletePlanStep: deleteSelectedPlanStep()
        case .movePlanStepUp: moveSelectedPlanStep(up: true)
        case .movePlanStepDown: moveSelectedPlanStep(up: false)
        case .markPlanStepTodo: setSelectedPlanStepStatus(.todo)
        case .markPlanStepStarted: setSelectedPlanStepStatus(.started)
        case .markPlanStepBlocked: setSelectedPlanStepStatus(.blocked)
        case .markPlanStepDone: setSelectedPlanStepStatus(.done)
        case .markPlanStepDeferred: setSelectedPlanStepStatus(.deferred)
        case .startPlanStepInChat: startSelectedPlanStep()
        case .archiveDonePlanSteps: archiveDonePlanSteps()
        case .addPlanDoc: choosePlanDocFromWorkspace()
        case .addPlanDecision: addPlanDecisionFromCommand()
        case .addPlanQuestion: addPlanQuestionFromCommand()
        case .addPlanLogEntry: addPlanLogEntryFromCommand()
        case .revisePlanInChat: revisePlanInChat()
        case .movePlanFolder: promptMovePlanFolder()
        case .archivePlan: archivePlan()
        case .deletePlan: confirmDeletePlan()
        case .save: saveActive()
        case .saveAll: saveAll()
        case .close: if !dismissPopupForEscape() { requestClosePane() }
        case .closeSplit: requestCloseSplit()
        case .closeOtherPanes: requestCloseOtherPanes()
        case .reopenClosedPane: withAnimation(Motion.spring) { reopenClosedPane() }
        case .closeWindow: window?.performClose(nil)
        case .expandPopup: expandPresentedPopup?()
        case .compare:
            guard let entry = comparisonEntry else { return false }
            fileModes[entry.id] = .comparison
        case .previousCursorPosition: guard canGoToPreviousCursorPosition else { return false }; goToPreviousCursorPosition()
        case .nextCursorPosition: guard canGoToNextCursorPosition else { return false }; goToNextCursorPosition()
        case .home: showHome(asPopup: asPopup)
        case .restoreDefaultEntries: restoreDefaultEntries()
        case .unifiedInput: inputFocusRequest += 1
        case .goToLine: guard buffer != nil else { return false }; beginGoToLine()
        case .findInFiles: showFindInFiles(asPopup: asPopup)
        case .find: activeFindController?.presentFind(query: nil)
        case .findAndReplace: guard let buffer else { return false }; buffer.presentFindBar(showReplace: true)
        case .findNext: activeFindController?.findNext()
        case .findPrevious: activeFindController?.findPrevious()
        case .previousConflict, .nextConflict: activeConflictNavigator?.move(forward: command == .nextConflict)
        case .previousPrompt: activeChatNavigator?.jumpToPrompt(forward: false)
        case .nextPrompt: activeChatNavigator?.jumpToPrompt(forward: true)
        case .findSelection:
            guard let controller = activeFindController, controller.supportsUseSelectionForFind else { return false }
            controller.useSelectionForFind()
        case .pasteAndMatchStyle:
            guard let textView = window?.firstResponder as? NSTextView, textView.isEditable else { return false }
            textView.pasteAsPlainText(nil)
        case .toggleComment: guard let buffer, buffer.canToggleComment else { return false }; buffer.toggleComment()
        case .indent: guard let buffer else { return false }; buffer.indent()
        case .outdent: guard let buffer else { return false }; buffer.outdent()
        case .toggleWordWrap: guard let buffer else { return false }; buffer.toggleWordWrap()
        case .togglePreview: guard canTogglePreview else { return false }; togglePreview()
        case .zoomIn, .zoomOut, .resetZoom:
            guard let target = activePreviewZoomTarget else { return false }
            switch command {
            case .zoomIn: previewZooms.zoomIn(target.url, default: target.initial)
            case .zoomOut: previewZooms.zoomOut(target.url, default: target.initial)
            default: previewZooms.reset(target.url, default: target.initial)
            }
        case .splitRight: splitBlank(.right)
        case .splitLeft: splitBlank(.left)
        case .splitAbove: splitBlank(.top)
        case .splitBelow: splitBlank(.bottom)
        case .resetSplitSizes: resetSplitSizes()
        case .undo, .redo: UndoCommands.perform(undo: command == .undo, window: self)
        case .openItem: WorkspaceRegistry.shared.chooseItem(for: self)
        case .openFolder: chooseMainFolder?()
        default:
            runContextCommand(command, entry: selectedEntry, asPopup: asPopup)
        }
        return true
    }
}
