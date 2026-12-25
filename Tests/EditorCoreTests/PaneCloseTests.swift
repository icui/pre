import Foundation
import Testing
@testable import EditorCore
@testable import PreAgents

struct PaneCloseTests {
    typealias Context = PaneCloseAction.Context

    @Test func closingEndsLiveWorkAndAsksOnlyWhileRunning() {
        let shell = SmartEntry(id: "terminal:1", kind: .terminal, title: "zsh", isPersistent: true)
        let chat = SmartEntry(id: "chat:1", kind: .chat, title: "Fix", isPersistent: true)
        let task = SmartEntry(id: SmartEntry.configuredTaskID(label: "Build"), kind: .build, title: "Build", isPersistent: true)
        let run = SmartEntry(id: "build:1", kind: .build, title: "swift build")
        #expect(PaneCloseAction.for(shell, Context(isLive: true)) == .endTerminal(confirm: false))
        #expect(PaneCloseAction.for(shell, Context(isBusy: true, isLive: true)) == .endTerminal(confirm: true))
        #expect(PaneCloseAction.for(shell, Context()) == .closePane)
        #expect(PaneCloseAction.for(chat, Context(isBusy: true, isLive: true)) == .finishChat(confirm: true))
        #expect(PaneCloseAction.for(chat, Context()) == .closePane)
        #expect(PaneCloseAction.for(task, Context(isBusy: true, isLive: true)) == .resetTask(confirm: true))
        #expect(PaneCloseAction.for(task, Context(isLive: true)) == .resetTask(confirm: false))
        #expect(PaneCloseAction.for(task, Context()) == .closePane)
        #expect(PaneCloseAction.for(run, Context(isBusy: true, isLive: true)) == .endTaskRun(confirm: true))
    }

    @Test func persistentPanesResetAndFilesAskOnlyWhenUnsaved() {
        let folder = SmartEntry(id: "folder:/tmp/a", kind: .mainFolder, title: "a", isPersistent: true)
        let changes = SmartEntry(id: "changes", kind: .changes, title: "Changes", isPersistent: true)
        let tasks = SmartEntry(id: SmartEntry.configureBuildID, kind: .tasksEditor, title: "Configure Task", isPersistent: true)
        let file = SmartEntry(id: "file:/tmp/a/A.swift", kind: .file, title: "A.swift")
        #expect(PaneCloseAction.for(folder, Context()) == .reset)
        #expect(PaneCloseAction.for(changes, Context()) == .reset)
        #expect(PaneCloseAction.for(tasks, Context()) == .reset)
        #expect(PaneCloseAction.for(tasks, Context(isUnsaved: true)) == .saveOrDiscard)
        #expect(PaneCloseAction.for(file, Context()) == .closePane)
        #expect(PaneCloseAction.for(file, Context(isUnsaved: true)) == .saveOrDiscard)
        #expect(PaneCloseAction.for(.terminalLauncher, Context()) == .closePane)
        #expect(PaneCloseAction.for(.chatLauncher, Context()) == .closePane)
    }
}
