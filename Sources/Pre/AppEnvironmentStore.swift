import Combine
import EditorCore
import Foundation

/// App-wide login-shell environment captured once per launch, layered with the user's
/// Settings `environment.pathOverride` and resolved CLI tool versions (`git`, `gh`, `claude`, `codex`, `agy`).
@MainActor
final class AppEnvironmentStore: ObservableObject {
    static let shared = AppEnvironmentStore()

    /// Inherited `PATH` received from launchd / Finder before login-shell capture.
    let inheritedPath: String = ProcessInfo.processInfo.environment["PATH"] ?? ""

    @Published private(set) var shellEnvironment: ShellEnvironment?
    @Published var pathOverride: String {
        didSet {
            guard pathOverride != oldValue else { return }
            if !isSyncingFromSettings {
                SettingsManager.shared.setGlobal(.string(pathOverride), forKey: SettingKey.environmentPathOverride.rawValue)
            }
            scheduleToolRefresh()
        }
    }
    @Published private(set) var resolvedTools: [ResolvedTool] = []
    @Published private(set) var isCapturingShell = false
    @Published private(set) var isCheckingTools = false

    private var captureTask: Task<ShellEnvironment, Never>?
    private var debounceTask: Task<Void, Never>?
    private var toolProbeTask: Task<Void, Never>?
    private var toolProbeGeneration = 0
    private var isSyncingFromSettings = false
    private var lastClaudeBinary = ""
    private var lastCodexBinary = ""
    private var lastAntigravityBinary = ""
    private var subscriptions = Set<AnyCancellable>()

    private init() {
        let initial = SettingsManager.shared.globalResolved()
        self.pathOverride = initial.string(for: .environmentPathOverride)
        self.lastClaudeBinary = initial.string(for: .agentClaudeBinary)
        self.lastCodexBinary = initial.string(for: .agentCodexBinary)
        self.lastAntigravityBinary = initial.string(for: .agentAntigravityBinary)

        SettingsManager.shared.globalChanged
            .sink { [weak self] in
                self?.syncFromSettings()
            }
            .store(in: &subscriptions)
    }

    private func syncFromSettings() {
        let resolved = SettingsManager.shared.globalResolved()
        let nextPath = resolved.string(for: .environmentPathOverride)
        let nextClaude = resolved.string(for: .agentClaudeBinary)
        let nextCodex = resolved.string(for: .agentCodexBinary)
        let nextAntigravity = resolved.string(for: .agentAntigravityBinary)

        var needsRefresh = false
        if nextPath != pathOverride {
            isSyncingFromSettings = true
            pathOverride = nextPath
            isSyncingFromSettings = false
            needsRefresh = true
        }
        if nextClaude != lastClaudeBinary || nextCodex != lastCodexBinary || nextAntigravity != lastAntigravityBinary {
            lastClaudeBinary = nextClaude
            lastCodexBinary = nextCodex
            lastAntigravityBinary = nextAntigravity
            needsRefresh = true
        }
        if needsRefresh {
            scheduleToolRefresh()
        }
    }

    /// Starts the one-time login-shell capture on app launch if it hasn't started yet.
    func startIfNeeded() {
        guard captureTask == nil, shellEnvironment == nil else { return }
        startCapture()
    }

    /// Awaits the one-time login-shell capture and returns the effective environment
    /// with the Settings `PATH` override applied on top.
    func environment() async -> [String: String] {
        let captured = await ensureCaptured()
        return captured.applyingPathOverride(pathOverride)
    }

    /// Current effective environment synchronously (falls back to inherited + common bins
    /// only if called before the initial launch capture finishes).
    var effectiveEnvironment: [String: String] {
        let base = shellEnvironment ?? ShellEnvironment.fallback(
            shell: ShellEnvironment.defaultUserShell(),
            reason: "Loading login shell environment"
        )
        return base.applyingPathOverride(pathOverride)
    }

    var effectivePath: String {
        effectiveEnvironment["PATH"] ?? ""
    }

    /// Re-runs the login-shell environment capture and refreshes resolved tools.
    func reloadShellEnvironment() {
        captureTask?.cancel()
        captureTask = nil
        startCapture()
    }

    /// Immediately re-resolves `git`, `gh`, `claude`, `codex`, and `agy` against the effective environment
    /// and any configured binary overrides.
    func refreshTools() {
        debounceTask?.cancel()
        debounceTask = nil
        toolProbeTask?.cancel()
        toolProbeGeneration += 1
        let generation = toolProbeGeneration
        isCheckingTools = true

        let resolved = SettingsManager.shared.globalResolved()
        let specs: [ToolSpec] = [
            ToolSpec(name: "git"),
            ToolSpec(name: "gh"),
            ToolSpec(name: "claude", executableOverride: resolved.string(for: .agentClaudeBinary)),
            ToolSpec(name: "codex", executableOverride: resolved.string(for: .agentCodexBinary)),
            ToolSpec(name: "agy", executableOverride: resolved.string(for: .agentAntigravityBinary))
        ]

        toolProbeTask = Task { [weak self] in
            guard let self else { return }
            let env = await self.environment()
            guard !Task.isCancelled else { return }
            let results = await ToolResolver.resolveAll(specs, in: env)
            guard !Task.isCancelled, self.toolProbeGeneration == generation else { return }
            self.resolvedTools = results
            self.isCheckingTools = false
        }
    }

    func clearPathOverride() {
        pathOverride = ""
        refreshTools()
    }

    /// Cancels in-flight login-shell capture and tool version probe tasks (e.g. during app quit)
    /// so cancelled probes do not schedule follow-up checks.
    func cancelPendingProbes() {
        debounceTask?.cancel()
        debounceTask = nil
        toolProbeTask?.cancel()
        toolProbeTask = nil
        captureTask?.cancel()
        captureTask = nil
        isCapturingShell = false
        isCheckingTools = false
    }

    private func ensureCaptured() async -> ShellEnvironment {
        if let shellEnvironment {
            return shellEnvironment
        }
        if captureTask == nil {
            startCapture()
        }
        if let task = captureTask {
            return await task.value
        }
        return ShellEnvironment.fallback(
            shell: ShellEnvironment.defaultUserShell(),
            reason: "Unavailable"
        )
    }

    private func startCapture() {
        isCapturingShell = true
        let task = Task {
            await ShellEnvironment.capture()
        }
        captureTask = task

        Task { [weak self] in
            let captured = await task.value
            guard let self, self.captureTask == task, !task.isCancelled else { return }
            self.shellEnvironment = captured
            self.isCapturingShell = false
            self.refreshTools()
        }
    }

    private func scheduleToolRefresh() {
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            self?.refreshTools()
        }
    }
}
