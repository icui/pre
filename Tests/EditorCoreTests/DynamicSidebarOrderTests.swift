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
    #expect(visible(1, 1) == [files[2].id, archives[1].id, problems.id])
    #expect(visible(0, 0) == [problems.id])
    #expect(visible(-1, -1) == Set(list.recent.map(\.id)))
    #expect(visible(1, 0, held: [files[1].id]) == [files[1].id, problems.id])
    list.setRecent(activity.sorted(list.recent, mode: mode, custom: [], limits: [.files: 0]))
    #expect(list.visiblePersistent == [pinned])
}
