import Foundation
import PreExecution

struct HostCapabilityReport: Codable, Sendable {
    let os: String
    let arch: String
    let hostname: String
    let operatingSystemVersion: String
    let processorCount: Int
    let capabilities: [String]
    let tools: [String: String]
    let selfCheck: SelfCheck

    struct SelfCheck: Codable, Sendable {
        let executionServicePassed: Bool
        let changeSetPassed: Bool
        let lineDecoderPassed: Bool
        let gitReadPassed: Bool
    }
}

@main
struct PreHostProbe {
    @MainActor
    static func main() throws {
        let service = ExecutionService(capabilities: [.task])
        let worktree = Worktree(workspace: .init(), host: .init())

        var emitted: [ExecutionEvent] = []
        let run = try service.start(in: worktree, kind: .task) { _, emit in
            emit(.output(.stdout, Data("hello\n".utf8)))
            emit(.finished(.exited(0)))
            return {}
        }
        var replayed: [ExecutionEvent] = []
        _ = try service.reattach(run.id) { replayed.append($0) }
        let outcome = try service.result(run.id)
        emitted = replayed
        let executionServicePassed = (outcome == .exited(0))
            && emitted == [.output(.stdout, Data("hello\n".utf8)), .finished(.exited(0))]

        let pathA = try RelativePath("a.txt")
        let pathB = try RelativePath("b.txt")
        let before = Snapshot(files: [pathA: Data("1".utf8)])
        let after = Snapshot(files: [
            pathA: Data("2".utf8),
            pathB: Data("3".utf8)
        ])
        let changes = ChangeSet(from: before, to: after)
        let changeSetPassed = changes.added == [pathB]
            && changes.modified == [pathA]
            && changes.removed.isEmpty

        var decoder = LineStreamDecoder()
        let lines = decoder.append(Data("one\r\ntwo\nthree".utf8))
        let tail = decoder.finish()
        let lineDecoderPassed = (lines == ["one", "two"] && tail == "three")

        let gitArgs = GitRead.arguments(["status"])
        let gitReadPassed = gitArgs == ["--literal-pathspecs", "--no-pager", "status"]
            && GitRead.environment["GIT_TERMINAL_PROMPT"] == "0"

        let report = HostCapabilityReport(
            os: currentOS(),
            arch: currentArch(),
            hostname: ProcessInfo.processInfo.hostName,
            operatingSystemVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            processorCount: ProcessInfo.processInfo.processorCount,
            capabilities: service.capabilities.map(\.rawValue).sorted(),
            tools: resolveTools(["git", "sh", "bash"]),
            selfCheck: .init(
                executionServicePassed: executionServicePassed,
                changeSetPassed: changeSetPassed,
                lineDecoderPassed: lineDecoderPassed,
                gitReadPassed: gitReadPassed
            )
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(report)
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data("\n".utf8))

        guard executionServicePassed && changeSetPassed && lineDecoderPassed && gitReadPassed else {
            exit(1)
        }
    }

    private static func currentOS() -> String {
        #if os(Linux)
        return "linux"
        #elseif os(macOS)
        return "macos"
        #elseif os(iOS)
        return "ios"
        #else
        return "unknown"
        #endif
    }

    private static func currentArch() -> String {
        #if arch(x86_64)
        return "x86_64"
        #elseif arch(arm64)
        return "arm64"
        #else
        return "unknown"
        #endif
    }

    private static func resolveTools(_ names: [String]) -> [String: String] {
        let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/local/bin:/usr/bin:/bin"
        let dirs = pathEnv.split(separator: ":").map(String.init)
        let fm = FileManager.default
        var found: [String: String] = [:]
        for name in names {
            for dir in dirs where !dir.isEmpty {
                let candidate = dir.hasSuffix("/") ? "\(dir)\(name)" : "\(dir)/\(name)"
                if fm.isExecutableFile(atPath: candidate) {
                    found[name] = candidate
                    break
                }
            }
        }
        return found
    }
}
