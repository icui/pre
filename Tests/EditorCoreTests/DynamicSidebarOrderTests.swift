import Foundation
import EditorCore
import Testing

@Test func dynamicSidebarActivityAndCustomOrder() {
    let file = SmartEntry(id: "a", kind: .file, title: "A")
    let build = SmartEntry(id: "b", kind: .build, title: "B")
    let archive = SmartEntry(id: "terminal-history:1", kind: .terminal, title: "Shell")
    let problems = SmartEntry.problems()
    let entries = [archive, file, build, problems]
    var activity = DynamicSidebarOrder()
    func sorted(_ mode: DynamicSidebarMode, held: [String]? = nil) -> [SmartEntry] {
        activity.sorted(entries, mode: mode, custom: ["Files", "Problems", "Files", "obsolete", "Builds", "Terminal History"], heldOrder: held)
    }
    activity.record(file.id)
    activity.record(build.id)
    activity.record(file.id)
    activity.record(problems.id)
    #expect(sorted(.entries) == [problems, file, build, archive])
    #expect(sorted(.groups) == [problems, build, file, archive])
    activity.record(file.id)
    #expect(sorted(.groups) == [file, problems, build, archive])
    activity.record(archive.id)
    #expect(sorted(.entries) == [archive, file, problems, build])
    #expect(sorted(.custom) == [file, problems, build, archive])
    #expect(sorted(.groups, held: [build.id, file.id, archive.id]) == [build, file, archive, problems])
}

@Test(arguments: DynamicSidebarMode.allCases)
func sidebarLimitsApplyToDynamicRows(mode: DynamicSidebarMode) {
    let files = (1...3).map { SmartEntry(id: "f\($0)", kind: .file, title: "File \($0)") }
    let archives = (1...2).map { SmartEntry(id: "terminal-history:\($0)", kind: .terminal, title: "Shell \($0)") }
    var pinned = files[0]
    pinned.isPersistent = true
    let problems = SmartEntry.problems()
    var list = SidebarList(entries: [pinned] + files.dropFirst() + archives + [problems])
    var activity = DynamicSidebarOrder()
    activity.record(files[2].id)
    activity.record(archives[1].id)
    func visible(_ fileCount: Int, _ terminalCount: Int, held: [String]? = nil) -> Set<String> {
        let ranked = activity.sorted(list.recent, mode: mode, custom: [], heldOrder: held,
                                     limits: [.files: fileCount, .history: terminalCount])
        return Set(ranked.map(\.id))
    }
    // Past terminals arrive newest-closed first and are chosen by closing time, not access.
    #expect(visible(1, 1) == [files[2].id, archives[0].id, problems.id])
    #expect(visible(0, 0) == [problems.id])
    #expect(visible(-1, -1) == Set(list.recent.map(\.id)))
    #expect(visible(1, 0, held: [files[1].id]) == [files[1].id, problems.id])
    list.setRecent(activity.sorted(list.recent, mode: mode, custom: [], limits: [.files: 0]))
    #expect(list.visiblePersistent == [pinned])
}

@Test(arguments: DynamicSidebarMode.allCases)
func pastTerminalsFollowClosingOrder(mode: DynamicSidebarMode) {
    // Newest closed first, as `.pre/terminal-history.json` stores them.
    let history = (1...3).map { SmartEntry(id: "terminal-history:\($0)", kind: .terminal, title: "Shell \($0)") }
    let file = SmartEntry(id: "f", kind: .file, title: "F")
    var activity = DynamicSidebarOrder()
    activity.record(history[2].id)
    activity.record(file.id)
    activity.record(history[1].id)
    let all = activity.sorted([file] + history, mode: mode, custom: [])
    #expect(all.filter { $0.id.hasPrefix("terminal-history:") } == history)
    #expect(activity.sorted([file] + history, mode: mode, custom: [], limits: [.history: 1]).contains(history[0]))
    #expect(!activity.sorted([file] + history, mode: mode, custom: [], limits: [.history: 1]).contains(history[1]))
    if mode != .custom { #expect(all.first == history[0]) }  // Viewing an old one still raises the group.
}

@Test(arguments: DynamicSidebarMode.allCases)
func commitAndPastChatLimitsKeepTheNewest(mode: DynamicSidebarMode) {
    // Commits arrive newest first (git log); past chats newest finished first.
    let commits = (1...5).map { SmartEntry(id: "git-commit/\($0)", kind: .commit, title: "C\($0)") }
    let chats = (1...4).map { SmartEntry(id: "chat:\($0)", kind: .chat, title: "Chat \($0)") }
    var activity = DynamicSidebarOrder()
    activity.record(commits[4].id)  // opening an old commit doesn't keep it visible
    activity.record(chats[3].id)
    let ranked = activity.sorted(commits + chats, mode: mode, custom: [],
                                 limits: [.commits: 3, .chats: 3])
    #expect(Set(ranked.map(\.id)) == Set((commits.prefix(3) + chats.prefix(3)).map(\.id)))
    let unlimited = activity.sorted(commits + chats, mode: mode, custom: [], limits: [.chats: -1])
    #expect(unlimited.count == commits.count + chats.count)
}

@Test func pastChatsListNewestFinishedFirst() {
    var chats = ChatSessions()
    let first = chats.add(provider: .fixture)
    let second = chats.add(provider: .fixture)
    let active = chats.add(provider: .fixture)
    chats.finish(second.id, at: Date(timeIntervalSince1970: 100))
    chats.finish(first.id, at: Date(timeIntervalSince1970: 200))
    #expect(chats.sidebarEntries.map(\.id) == [active.id, first.id, second.id])
}

@Test(arguments: DynamicSidebarMode.allCases)
func droppedFileLeadsUntilNextActivity(mode: DynamicSidebarMode) {
    let a = SmartEntry(id: "a", kind: .file, title: "A")
    let b = SmartEntry(id: "b", kind: .file, title: "B")
    var activity = DynamicSidebarOrder()
    func visible() -> [SmartEntry] {
        activity.sorted([a, b], mode: mode, custom: [], limits: [.files: 1], preferredOrder: ["a", "b"])
    }
    activity.recordDrop(b.id)
    #expect(visible() == [b])
    activity.record(a.id)
    #expect(visible() == [a])
}
