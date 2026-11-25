import Foundation
import Testing
@testable import EditorCore

struct ViewCloseTests {
    typealias Context = ViewCloseAction.Context

    @Test func closingEndsLiveWorkAndAsksOnlyWhileRunning() {
        let shell = SmartEntry(id: "terminal:1", kind: .terminal, title: "zsh", isPersistent: true)
        let chat = SmartEntry(id: "chat:1", kind: .chat, title: "Fix", isPersistent: true)
        let task = SmartEntry(id: SmartEntry.configuredTaskID(label: "Build"), kind: .build, title: "Build", isPersistent: true)
        let run = SmartEntry(id: "build:1", kind: .build, title: "swift build")
        #expect(ViewCloseAction.for(shell, Context(isLive: true)) == .endTerminal(confirm: false))
        #expect(ViewCloseAction.for(shell, Context(isBusy: true, isLive: true)) == .endTerminal(confirm: true))
        #expect(ViewCloseAction.for(shell, Context()) == .closeView)
        #expect(ViewCloseAction.for(chat, Context(isBusy: true, isLive: true)) == .finishChat(confirm: true))
        #expect(ViewCloseAction.for(chat, Context()) == .closeView)
        #expect(ViewCloseAction.for(task, Context(isBusy: true, isLive: true)) == .resetTask(confirm: true))
        #expect(ViewCloseAction.for(task, Context(isLive: true)) == .resetTask(confirm: false))
        #expect(ViewCloseAction.for(task, Context()) == .closeView)
        #expect(ViewCloseAction.for(run, Context(isBusy: true, isLive: true)) == .endTaskRun(confirm: true))
    }

    @Test func persistentViewsResetAndFilesAskOnlyWhenUnsaved() {
        let folder = SmartEntry(id: "folder:/tmp/a", kind: .mainFolder, title: "a", isPersistent: true)
        let changes = SmartEntry(id: "changes", kind: .changes, title: "Changes", isPersistent: true)
        let tasks = SmartEntry(id: SmartEntry.configureBuildID, kind: .tasksEditor, title: "Configure Task", isPersistent: true)
        let file = SmartEntry(id: "file:/tmp/a/A.swift", kind: .file, title: "A.swift")
        #expect(ViewCloseAction.for(folder, Context()) == .reset)
        #expect(ViewCloseAction.for(changes, Context()) == .reset)
        #expect(ViewCloseAction.for(tasks, Context()) == .reset)
        #expect(ViewCloseAction.for(tasks, Context(isUnsaved: true)) == .saveOrDiscard)
        #expect(ViewCloseAction.for(file, Context()) == .closeView)
        #expect(ViewCloseAction.for(file, Context(isUnsaved: true)) == .saveOrDiscard)
        #expect(ViewCloseAction.for(.terminalLauncher, Context()) == .closeView)
        #expect(ViewCloseAction.for(.chatLauncher, Context()) == .closeView)
    }
}
