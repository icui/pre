import Foundation
import PreExecution

/// Specification for an external CLI tool that Pre probes for availability and version.
public struct ToolSpec: Equatable, Identifiable, Sendable {
    public let name: String
    public let executableOverride: String?
    public let versionArguments: [String]

    public var id: String { name }

    public init(name: String, executableOverride: String? = nil, versionArguments: [String] = ["--version"]) {
        self.name = name
        self.executableOverride = executableOverride
        self.versionArguments = versionArguments
    }

    public static let standardTools: [ToolSpec] = [
        ToolSpec(name: "git"),
        ToolSpec(name: "gh"),
        ToolSpec(name: "claude"),
        ToolSpec(name: "codex")
    ]
}

/// Result of resolving a single CLI executable and checking its version.
public struct ResolvedTool: Equatable, Identifiable, Sendable {
    public enum Status: Equatable, Sendable {
        case found(path: String, version: String)
        case versionUnavailable(path: String, detail: String)
        case notFound
    }

    public let name: String
    public let status: Status

    public var id: String { name }

    public init(name: String, status: Status) {
        self.name = name
        self.status = status
    }

    public var executablePath: String? {
        switch status {
        case .found(let path, _), .versionUnavailable(let path, _): return path
        case .notFound: return nil
        }
    }

    public var version: String? {
        if case .found(_, let version) = status { return version }
        return nil
    }

    public var isAvailable: Bool {
        if case .found = status { return true }
        return false
    }
}

/// Resolves external CLIs against an environment and probes their versions via `ProcessRunner`.
public enum ToolResolver {
    public static func resolve(
        _ spec: ToolSpec,
        in environment: [String: String],
        runner: ProcessRunner = .shared,
        timeout: TimeInterval = 5.0
    ) async -> ResolvedTool {
        let lookupName: String = {
            if let override = spec.executableOverride?.trimmingCharacters(in: .whitespacesAndNewlines), !override.isEmpty {
                return override
            }
            return spec.name
        }()
        guard let url = ShellEnvironment.resolveExecutable(named: lookupName, in: environment) else {
            return ResolvedTool(name: spec.name, status: .notFound)
        }

        let request = ProcessRequest(
            executable: url.path,
            arguments: spec.versionArguments,
            environment: environment,
            stdin: nil,
            terminationGracePeriod: 0.5
        )
        let output = await runner.run(request, timeout: timeout)

        if output.outcome.isSuccess, let line = firstNonEmptyLine(stdout: output.stdout, stderr: output.stderr) {
            return ResolvedTool(name: spec.name, status: .found(path: url.path, version: line))
        }

        let detail: String
        if let errLine = firstNonEmptyLine(stdout: output.stderr, stderr: output.stdout) {
            detail = errLine
        } else {
            switch output.outcome {
            case .exited(let code): detail = "Exited with status \(code)"
            case .signaled(let sig): detail = "Terminated by signal \(sig)"
            case .cancelled: detail = "Timed out"
            case .failedToLaunch(let message): detail = message
            case .exitStatusUnavailable(let message): detail = message
            }
        }
        return ResolvedTool(name: spec.name, status: .versionUnavailable(path: url.path, detail: detail))
    }

    public static func resolveAll(
        _ specs: [ToolSpec] = ToolSpec.standardTools,
        in environment: [String: String],
        runner: ProcessRunner = .shared,
        timeout: TimeInterval = 5.0
    ) async -> [ResolvedTool] {
        await withTaskGroup(of: (Int, ResolvedTool).self) { group in
            for (index, spec) in specs.enumerated() {
                group.addTask {
                    let tool = await resolve(spec, in: environment, runner: runner, timeout: timeout)
                    return (index, tool)
                }
            }
            var ordered = Array<ResolvedTool?>(repeating: nil, count: specs.count)
            for await (index, tool) in group {
                ordered[index] = tool
            }
            return ordered.compactMap { $0 }
        }
    }

    public static func firstNonEmptyLine(stdout: Data, stderr: Data) -> String? {
        for data in [stdout, stderr] {
            let text = String(decoding: data, as: UTF8.self)
            for line in text.split(whereSeparator: \.isNewline) {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
        }
        return nil
    }
}
