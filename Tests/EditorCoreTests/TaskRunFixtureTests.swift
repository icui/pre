import EditorCore
import Foundation
import Testing

/// Replays structured run fixtures through the shared task run model the way a window does:
/// events reach an entry only while their run ID is its current run.
@MainActor
struct TaskRunFixtureTests {
    struct Client {
        var runs = TaskRuns()
        var outputs: [ProcessRunID: TaskRunOutput] = [:]
        var problems = WindowProblems()
        let root = URL(fileURLWithPath: "/project")

        mutating func start(_ runID: ProcessRunID, entry: SmartEntry.ID? = nil, label: String = "Build") -> TaskRun {
            let task = TaskDefinition(label: label, command: "swift", args: ["build"])
            let run: TaskRun
            if let entry, runs.run(entry) != nil {
                if let old = runs.run(entry)?.runID { outputs[old] = nil }
                problems.resetRun(entry)
                run = runs.prepareRerun(entry, runID: runID, host: .thisMac, resolvedCommand: "swift build", workingDirectory: root)!
            } else {
                run = runs.add(id: entry, runID: runID, host: .thisMac, task: task, resolvedCommand: "swift build", workingDirectory: root)
            }
            outputs[runID] = TaskRunOutput(runID: runID, entryID: run.id, taskLabel: run.title, workingDirectory: root, workspaceRoot: root)
            return run
        }

        /// Mirrors `WorkspaceWindowModel.receiveTaskEvent`.
        mutating func receive(_ event: ExecutionEvent, runID: ProcessRunID) {
            guard let run = runs.entry(for: runID), var output = outputs[runID] else { return }
            let found = output.receive(event, fileExists: { $0.hasPrefix("/project/Sources/") })
            outputs[runID] = output
            if !found.isEmpty {
                problems.append(found, for: run.id, taskLabel: run.title)
                runs.setProblemCount(problems.problems(for: run.id).count, for: runID)
            }
            if case .finished(let outcome) = event { runs.finish(runID, outcome: outcome) }
        }
    }

    func fixture(_ name: String) throws -> TaskRunFixture {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/TaskRuns"))
        return try TaskRunFixture.load(url)
    }

    @Test("A rerun ignores the replaced run and unknown runs, and output stays bounded")
    func rerunStaleAndTruncated() throws {
        let fixture = try fixture("rerun-stale-truncated")
        var client = Client()
        let first = try #require(fixture.runIDs["first"]), second = try #require(fixture.runIDs["second"])
        let entry = SmartEntry.configuredTaskID(label: "Build")

        var events = fixture.events[...]
        let (id0, e0) = events.removeFirst()
        _ = client.start(first, entry: entry)
        client.receive(e0, runID: id0)
        #expect(client.problems.problems(for: entry).map(\.line) == [3])

        // Rerun in the same entry and folder: the first run's later output and exit are stale.
        _ = client.start(second, entry: entry)
        for (id, event) in events { client.receive(event, runID: id) }

        let run = try #require(client.runs.run(entry))
        #expect(run.runID == second)
        #expect(run.state == .exited(2))
        #expect(client.outputs[first] == nil)
        let output = try #require(client.outputs[second])
        let lines = client.problems.problems(for: entry).map(\.line)
        #expect(lines == [7, 1])
        #expect(!client.problems.all.contains { $0.message.contains("replaced run") || $0.message.contains("never started") || $0.message.contains("after exit") })
        #expect(run.problemCount == 2)
        #expect(client.problems.problems(for: entry).allSatisfy { $0.id.contains(second.description) })

        // 40,000 × 64 bytes is past the 2 MB bound: the oldest output went, the tail stayed.
        #expect(output.text.utf8.count <= TaskRunOutput.maxBytes)
        #expect(output.droppedBytes > 0)
        let sent = fixture.steps.prefix { $0.exit == nil || $0.run != "second" }.filter { $0.run == "second" }
            .reduce(0) { $0 + ($1.text?.utf8.count ?? 0) * ($1.repeat ?? 1) }
        #expect(output.text.utf8.count + output.droppedBytes == sent)
        #expect(output.text.hasSuffix("tail line\n"))
        #expect(!output.text.contains("after exit"))
    }

    @Test("Diagnostics stop at the bound and a stopped run ignores its late exit")
    func manyDiagnosticsStopped() throws {
        let fixture = try fixture("many-diagnostics-stopped")
        var client = Client()
        let build = try #require(fixture.runIDs["build"])
        let run = client.start(build)
        for (id, event) in fixture.events { client.receive(event, runID: id) }

        let output = try #require(client.outputs[build])
        #expect(output.problems.count == TaskRunOutput.maxProblems)
        #expect(output.droppedProblems == 1202 - TaskRunOutput.maxProblems)
        #expect(client.problems.problems(for: run.id).count == TaskRunOutput.maxProblems)
        #expect(client.runs.run(run.id)?.state == .stopped)
        #expect(client.runs.run(run.id)?.problemCount == TaskRunOutput.maxProblems)
    }

    @Test("Concurrent runs of one task in one folder keep separate output and Problems")
    func concurrentRunsInOneFolder() throws {
        var client = Client()
        let a = ProcessRunID(), b = ProcessRunID()
        let runA = client.start(a, entry: SmartEntry.configuredTaskID(label: "Build"))
        let runB = client.start(b)
        client.receive(.pty(Data("Sources/A.swift:1:1: error: a\n".utf8)), runID: a)
        client.receive(.pty(Data("Sources/B.swift:2:1: error: b\n".utf8)), runID: b)
        client.receive(.finished(.exited(0)), runID: b)
        #expect(client.problems.problems(for: runA.id).map(\.line) == [1])
        #expect(client.problems.problems(for: runB.id).map(\.line) == [2])
        #expect(client.runs.run(runA.id)?.state == .running)
        #expect(client.runs.run(runB.id)?.state == .exited(0))
        #expect(client.outputs[a]?.text == "Sources/A.swift:1:1: error: a\n")
    }
}
