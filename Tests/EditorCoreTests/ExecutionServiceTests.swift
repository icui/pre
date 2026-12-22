import Foundation
import PreExecution
import Testing

@MainActor
@Suite struct ExecutionServiceTests {
    @Test func offlineTask() async throws {
        let service = ExecutionService()
        let tree = Worktree(workspace: .init(), host: .init())
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Local task " + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let request = ProcessRequest(
            executable: "/bin/sh",
            arguments: ["-c", "printf ready; printf warning >&2; exec /bin/sleep 10"],
            workingDirectory: folder, environment: ["PATH": ""]
        )
        var events: [ExecutionEvent] = []
        let run = try service.startTask(request, in: tree) { events.append($0) }
        defer { service.close(run.id) }
        for _ in 0..<200 where events.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(events.contains(.output(.stdout, Data("ready".utf8))))
        #expect(events.contains(.output(.stderr, Data("warning".utf8))))
        #expect(try service.result(run.id) == nil)
        let approval = RunApproval(id: "pending", summary: "Review change")
        try service.setApprovals([approval], for: run.id)
        try service.observe(run.id, with: nil)
        var replay: [ExecutionEvent] = []
        let attached = try service.reattach(run.id) { replay.append($0) }
        #expect(attached == run)
        #expect(try service.approvals(run.id) == [approval])
        #expect(replay == events)
        try service.stop(run.id)
        for _ in 0..<300 where replay.count == events.count { try await Task.sleep(for: .milliseconds(10)) }
        #expect(replay.last == .finished(.cancelled))
        #expect(try service.approvals(run.id).isEmpty)
        #expect(try service.result(run.id) == .cancelled)
        let next = try service.start(in: tree, kind: .task) { _, emit in
            emit(.finished(.exited(7)))
            return {}
        }
        #expect(next.id != run.id)
        #expect(try service.result(next.id) == .exited(7))
        #expect(try service.result(run.id) == .cancelled)
    }

    @Test func ptyReplayAndClose() throws {
        let service = ExecutionService()
        let tree = Worktree(workspace: .init(), host: .init())
        let run = try service.start(in: tree, kind: .task) { _, emit in
            emit(.pty(Data(repeating: 1, count: 2 * 1024 * 1024)))
            emit(.pty(Data([2])))
            emit(.finished(.exited(0)))
            emit(.finished(.exited(9)))
            return {}
        }
        var events: [ExecutionEvent] = []
        _ = try service.reattach(run.id) { events.append($0) }
        #expect(events == [.pty(Data([2])), .finished(.exited(0))])
        var sequences: [Int] = []
        let gap = try service.replay(run.id, after: 0) { index, _ in sequences.append(index) }
        #expect(gap && sequences == [2, 3])
        sequences = []
        let resumed = try service.replay(run.id, after: 2) { index, _ in sequences.append(index) }
        #expect(!resumed && sequences == [3])
        #expect(try service.result(run.id) == .exited(0))
        service.close(run.id)
        #expect(throws: ExecutionError.unknownRun(run.id)) { try service.result(run.id) }
    }

    @Test func recordedPaths() throws {
        for path in ["", "/etc", "..", "a/../b", "./a", "a//b", "a/"] {
            let data = try JSONEncoder().encode(path)
            #expect(throws: ExecutionError.invalidPath(path)) {
                try JSONDecoder().decode(RelativePath.self, from: data)
            }
        }
        let path = try RelativePath("sub/file name")
        let changes = ChangeSet(from: Snapshot(files: [path: Data([1])]), to: Snapshot(files: [path: Data([2])]))
        #expect(changes.modified == [path])
    }
}
