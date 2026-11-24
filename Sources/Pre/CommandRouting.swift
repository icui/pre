import AppKit
import EditorCore
import SwiftUI

extension View {
    func commandShortcut(_ command: EditorCommand, _ registry: CommandRegistry) -> some View {
        let parts = registry.shortcuts[command]?.split(separator: "+") ?? []
        var modifiers: EventModifiers = []
        if parts.contains("cmd") { modifiers.insert(.command) }
        if parts.contains("ctrl") { modifiers.insert(.control) }
        if parts.contains("shift") { modifiers.insert(.shift) }
        if parts.contains("opt") { modifiers.insert(.option) }
        return keyboardShortcut(parts.last.map { key in
            let equivalent: KeyEquivalent
            switch key {
            case "return": equivalent = .return
            case "left": equivalent = .leftArrow
            case "right": equivalent = .rightArrow
            case "up": equivalent = .upArrow
            case "down": equivalent = .downArrow
            case "delete": equivalent = .delete
            default: equivalent = KeyEquivalent(Character(String(key)))
            }
            return KeyboardShortcut(equivalent, modifiers: modifiers)
        })
    }
}

extension WorkspaceWindowModel {
    func run(_ command: GitFileCommand, path: String, group: String) {
        guard GitFileCommand.available(in: group).contains(command),
              let change = git?.changes(in: group).first(where: { $0.path == path }) else { return }
        switch command {
        case .stage, .markResolved: stage([change])
        case .unstage: unstage([change])
        case .discard: discard([change])
        }
    }

    func available(_ command: EditorCommand, entry: SmartEntry?) -> Bool {
        switch command {
        case .openEntry, .peekEntry, .openRight, .openLeft, .openAbove, .openBelow, .closeEntry:
            return entry != nil
        case .togglePin: return entry.map(canTogglePin) ?? false
        case .newFile, .newFolder: return canCreateNewItem
        case .renameFile, .duplicateFile, .moveToTrash: return canMutateTargetFileItem
        case .revealInFinder: return canRevealTargetInFinder
        default:
            guard let git else { return false }
            return GitCommandContext(status: git.status, hasRemotes: !git.remotes.isEmpty,
                                     canPush: git.pushArguments != nil, remoteBusy: remoteAction != nil).allows(command)
        }
    }

    func runContextCommand(_ command: EditorCommand, entry: SmartEntry?) {
        guard available(command, entry: entry) else { return }
        switch command {
        case .openEntry, .openRight, .openLeft, .openAbove, .openBelow:
            if let entry { openSidebarCommand(entry, command.splitEdge) }
        case .closeEntry: if let entry { closeFromSidebar(entry, bySwipe: false) }
        case .togglePin: if let entry { _ = dismissRevealedClose(); togglePin(entry) }
        case .peekEntry: if let entry { presentPopup(entry) }
        case .newFile: promptNewFile()
        case .newFolder: promptNewFolder()
        case .renameFile: promptRename()
        case .duplicateFile: _ = duplicateItem()
        case .moveToTrash: requestMoveToTrash()
        case .revealInFinder: revealInFinder()
        case .stageAll: if let git { stage(git.changes(in: "Unstaged") + git.changes(in: "Untracked")) }
        case .unstageAll: if let git { unstage(git.changes(in: "Staged")) }
        case .fetch: fetch()
        case .pull: pull()
        case .push: push()
        case .newBranch: newBranch()
        default: break
        }
    }
}

struct ContextCommands: Commands {
    @FocusedObject private var window: WorkspaceWindowModel?

    var body: some Commands {
        CommandMenu("Workspace") {
            ForEach([EditorCommand.openEntry, .peekEntry, .openRight, .openLeft, .openAbove, .openBelow, .closeEntry, .stageAll, .unstageAll, .fetch, .pull, .push, .newBranch], id: \.self) { command in
                Button(command.descriptor.title) { window?.runContextCommand(command, entry: window?.selectedEntry) }
                    .commandShortcut(command, window?.commands ?? CommandRegistry())
                    .disabled(window?.available(command, entry: window?.selectedEntry) != true)
            }
        }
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
