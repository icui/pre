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
