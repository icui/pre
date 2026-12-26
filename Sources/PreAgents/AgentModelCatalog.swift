import Foundation
import PreExecution

/// Result of reading or probing an agent CLI's available model catalog on the executing machine.
public enum AgentModelCatalogResult: Equatable, Sendable {
    /// Discovered models, including the provider's default option.
    case models([AgentModelOption])
    /// The account explicitly has no model catalog yet (e.g. missing Codex `models_cache.json`).
    case empty
    /// Probing failed, timed out, or isn't supported for this configuration; keep any existing cache.
    case unavailable
}

/// Shared cross-platform (macOS + Linux) model catalog discovery for local Mac chats and `pre-server`.
public enum AgentModelCatalogFetcher {
    /// Resolves the Codex home directory (`codexHome`, else `CODEX_HOME`, else `<home>/.codex`).
    public static func codexHomeURL(
        codexHome: String? = nil,
        environment: [String: String],
        homeDirectory: String? = nil
    ) -> URL {
        let baseHome = homeDirectory ?? NSHomeDirectory()
        let raw = (codexHome ?? environment["CODEX_HOME"])?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let raw, !raw.isEmpty {
            let expanded = expandTilde(raw, home: baseHome)
            return URL(fileURLWithPath: expanded, isDirectory: true)
        }
        return URL(fileURLWithPath: baseHome, isDirectory: true).appendingPathComponent(".codex", isDirectory: true)
    }

    /// Reads Codex's `models_cache.json` without launching a CLI process.
    public static func fetchCodex(
        codexHome: String? = nil,
        environment: [String: String],
        homeDirectory: String? = nil
    ) async -> AgentModelCatalogResult {
        let cache = codexHomeURL(codexHome: codexHome, environment: environment, homeDirectory: homeDirectory)
            .appendingPathComponent("models_cache.json")
        return await Task.detached(priority: .utility) {
            guard FileManager.default.fileExists(atPath: cache.path) else {
                return .empty
            }
            guard let data = try? Data(contentsOf: cache),
                  let models = AgentModelOption.decodedCodexCatalog(from: data) else {
                return .unavailable
            }
            return .models(AgentModelOption.builtInModels(for: .codex) + models)
        }.value
    }

    /// Runs `<executable> models` to read Antigravity's available models without a prompt.
    public static func fetchAntigravity(
        executable: String,
        workingDirectory: URL,
        environment: [String: String],
        runner: ProcessRunner = .shared,
        timeout: TimeInterval = 15
    ) async -> AgentModelCatalogResult {
        let request = ProcessRequest(
            executable: executable,
            arguments: ["models"],
            workingDirectory: workingDirectory,
            environment: environment
        )
        let result = await runner.run(request, timeout: timeout)
        guard result.outcome.isSuccess else { return .unavailable }
        let models = AgentModelOption.antigravityModels(fromList: String(decoding: result.stdout, as: UTF8.self))
        return models.isEmpty ? .unavailable : .models(models)
    }

    /// Reads Claude Code's available models via a zero-turn `initialize` control request (0 tokens).
    public static func fetchClaude(
        executable: String,
        workingDirectory: URL,
        environment: @escaping @Sendable () async -> [String: String],
        runner: ProcessRunner = .shared,
        timeout: TimeInterval = 15
    ) async -> AgentModelCatalogResult {
        let requestID = "pre-init"
        guard let input = ClaudeControlCodec.initializeRequest(requestID: requestID) else {
            return .unavailable
        }
        var request = ProcessRequest(
            executable: executable,
            arguments: ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"],
            workingDirectory: workingDirectory,
            stdin: input,
            terminationGracePeriod: 2
        )
        request.keepsStdinOpen = true

        let state = ClaudeModelProbeState()
        return await withCheckedContinuation { continuation in
            state.setContinuation(continuation)
            let run = runner.startRaw(request, environmentProvider: environment, onData: { stream, chunk in
                guard stream == .stdout else { return }
                for line in state.append(chunk) {
                    guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                          AgentJSON.string(object, "type") == "control_response",
                          let response = AgentJSON.dict(object, "response") else { continue }
                    let models = AgentJSON.dict(response, "response").map(AgentModelOption.claudeModels(from:)) ?? []
                    if !models.isEmpty || AgentJSON.string(response, "request_id") == requestID {
                        state.finish(models.isEmpty ? .unavailable : .models(models))
                        return
                    }
                }
            }, onFinished: { _ in
                state.finish(.unavailable)
            })
            state.setRun(run)
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                state.finish(.unavailable)
            }
        }
    }

    /// Resolved executable path + modification time stamp for detecting CLI updates.
    public static func binaryStamp(
        executable: String,
        environment: [String: String],
        workingDirectory: URL? = nil
    ) -> String? {
        guard let binary = ShellEnvironment.resolveExecutable(
            named: executable,
            in: environment,
            workingDirectory: workingDirectory
        )?.resolvingSymlinksInPath(),
              let modified = try? FileManager.default.attributesOfItem(atPath: binary.path)[.modificationDate] as? Date
        else { return nil }
        return "\(binary.path)@\(modified.timeIntervalSince1970)"
    }

    private static func expandTilde(_ path: String, home: String) -> String {
        guard path == "~" || path.hasPrefix("~/") else { return path }
        let base = home.hasSuffix("/") && home.count > 1 ? String(home.dropLast()) : home
        return base + path.dropFirst()
    }
}

private final class ClaudeModelProbeState: @unchecked Sendable {
    private let lock = NSLock()
    private var decoder = LineStreamDecoder()
    private var continuation: CheckedContinuation<AgentModelCatalogResult, Never>?
    private var run: ProcessRun?
    private var done = false

    func setContinuation(_ continuation: CheckedContinuation<AgentModelCatalogResult, Never>) {
        lock.withLock { self.continuation = continuation }
    }

    func setRun(_ run: ProcessRun) {
        let stopNow = lock.withLock { () -> Bool in
            self.run = run
            return done
        }
        if stopNow { run.cancel() }
    }

    func append(_ chunk: Data) -> [String] {
        lock.withLock { decoder.append(chunk) }
    }

    func finish(_ result: AgentModelCatalogResult) {
        let (continuation, run) = lock.withLock { () -> (CheckedContinuation<AgentModelCatalogResult, Never>?, ProcessRun?) in
            guard !done else { return (nil, nil) }
            done = true
            let cont = self.continuation
            let active = self.run
            self.continuation = nil
            self.run = nil
            return (cont, active)
        }
        run?.cancel()
        continuation?.resume(returning: result)
    }
}
