#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation

/// Captures the user's login-shell environment once per launch, applies an optional Settings
/// `PATH` override on top, and resolves executables against the resulting `PATH`.
public struct ShellEnvironment: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        case loginShell(shell: String)
        case fallback(shell: String, reason: String)
    }

    public let values: [String: String]
    public let source: Source

    public init(values: [String: String], source: Source) {
        self.values = values
        self.source = source
    }

    /// Standard user and Homebrew bin directories used when login-shell capture falls back.
    public static func commonBinDirectories(homeDirectory: String = NSHomeDirectory()) -> [String] {
        let home = homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory
        return [
            "\(home)/.local/bin",
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin"
        ]
    }

    /// Returns the user's configured login shell (`SHELL`, then `getpwuid`, then `/bin/zsh`).
    public static func defaultUserShell(
        inherited: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) -> String {
        if let envShell = inherited["SHELL"], !envShell.isEmpty, fileManager.isExecutableFile(atPath: envShell) {
            return envShell
        }
        if let pw = getpwuid(getuid()), let shellPtr = pw.pointee.pw_shell {
            let pwShell = String(cString: shellPtr)
            if !pwShell.isEmpty, fileManager.isExecutableFile(atPath: pwShell) {
                return pwShell
            }
        }
        return "/bin/zsh"
    }

    #if os(macOS)
    /// Captures the user's login-shell environment by running `<shell> -l -i -c` with `/dev/null`
    /// on stdin and unique start/end sentinel markers around `/usr/bin/env -0`. Falls back to the
    /// inherited environment plus common bin directories if the shell fails or times out.
    public static func capture(
        shell: String? = nil,
        inherited: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = NSHomeDirectory(),
        timeout: TimeInterval = 5.0,
        runner: ProcessRunner = .shared
    ) async -> ShellEnvironment {
        let shellPath = shell ?? defaultUserShell(inherited: inherited)
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let startMarker = "__PRE_ENV_START_\(token)__"
        let endMarker = "__PRE_ENV_END_\(token)__"
        let command = "printf '%s' '\(startMarker)'; /usr/bin/env -0; printf '%s' '\(endMarker)'"

        var isHomeDir: ObjCBool = false
        let cwd: URL? = (FileManager.default.fileExists(atPath: homeDirectory, isDirectory: &isHomeDir) && isHomeDir.boolValue)
            ? URL(fileURLWithPath: homeDirectory)
            : nil

        // Stdin is `nil` so `ProcessRunner` connects it to `/dev/null` and rc prompts never hang.
        let request = ProcessRequest(
            executable: shellPath,
            arguments: ["-l", "-i", "-c", command],
            workingDirectory: cwd,
            environment: inherited,
            stdin: nil,
            terminationGracePeriod: 0.5
        )

        let output = await runner.run(request, timeout: timeout)

        if output.outcome.isCancelled {
            return fallback(
                shell: shellPath,
                inherited: inherited,
                homeDirectory: homeDirectory,
                reason: "Login shell timed out after \(formattedSeconds(timeout))s"
            )
        }

        if case .failedToLaunch(let message) = output.outcome {
            return fallback(
                shell: shellPath,
                inherited: inherited,
                homeDirectory: homeDirectory,
                reason: message
            )
        }

        if let parsed = parseNullDelimitedEnvironment(output.stdout, startMarker: startMarker, endMarker: endMarker),
           !parsed.isEmpty {
            var cleaned = removingShellState(from: parsed)
            if cleaned["PATH"]?.isEmpty ?? true {
                cleaned["PATH"] = fallbackPath(from: inherited["PATH"], homeDirectory: homeDirectory)
            }
            return ShellEnvironment(values: cleaned, source: .loginShell(shell: shellPath))
        }

        let reason: String
        switch output.outcome {
        case .exited(let code) where code != 0:
            reason = "Login shell exited with status \(code)"
        case .signaled(let sig):
            reason = "Login shell terminated by signal \(sig)"
        case .exitStatusUnavailable(let message):
            reason = message
        default:
            reason = "Could not parse environment from login shell output"
        }
        return fallback(shell: shellPath, inherited: inherited, homeDirectory: homeDirectory, reason: reason)
    }
    #endif

    /// Builds a fallback environment from `inherited` plus common bin directories (`~/.local/bin`,
    /// `/opt/homebrew/bin`, `/usr/local/bin`, system bin dirs) ahead of system defaults.
    public static func fallback(
        shell: String,
        inherited: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = NSHomeDirectory(),
        reason: String
    ) -> ShellEnvironment {
        var merged = removingShellState(from: inherited)
        merged["PATH"] = fallbackPath(from: inherited["PATH"], homeDirectory: homeDirectory)
        return ShellEnvironment(values: merged, source: .fallback(shell: shell, reason: reason))
    }

    private static func removingShellState(from environment: [String: String]) -> [String: String] {
        var cleaned = environment
        for key in ["_", "PWD", "OLDPWD", "SHLVL"] {
            cleaned.removeValue(forKey: key)
        }
        return cleaned
    }

    /// Extracts NUL-delimited `KEY=VALUE` entries between `startMarker` and `endMarker`,
    /// ignoring any startup banners, MOTDs, or rc output before `startMarker` or after `endMarker`.
    public static func parseNullDelimitedEnvironment(
        _ data: Data,
        startMarker: String,
        endMarker: String
    ) -> [String: String]? {
        let startBytes = Data(startMarker.utf8)
        let endBytes = Data(endMarker.utf8)
        guard let startRange = data.range(of: startBytes),
              let endRange = data.range(of: endBytes, in: startRange.upperBound..<data.endIndex)
        else {
            return nil
        }

        let payload = data[startRange.upperBound..<endRange.lowerBound]
        var result: [String: String] = [:]
        var cursor = payload.startIndex
        let nul: UInt8 = 0x00
        let equals: UInt8 = 0x3D

        while cursor < payload.endIndex {
            let entryEnd = payload[cursor...].firstIndex(of: nul) ?? payload.endIndex
            let entry = payload[cursor..<entryEnd]
            if let eqIndex = entry.firstIndex(of: equals), eqIndex > entry.startIndex {
                let key = String(decoding: entry[entry.startIndex..<eqIndex], as: UTF8.self)
                let value = String(decoding: entry[entry.index(after: eqIndex)..<entry.endIndex], as: UTF8.self)
                result[key] = value
            }
            if entryEnd < payload.endIndex {
                cursor = payload.index(after: entryEnd)
            } else {
                break
            }
        }
        return result
    }

    /// Applies an optional user-editable `PATH` override on top of this environment.
    ///
    /// Lookup order:
    /// - When `pathOverride` is nil or blank, returns `values` unchanged.
    /// - Colon-separated entries have leading `~` expanded.
    /// - If any segment is `$PATH` or `${PATH}`, the captured `PATH` is expanded at that position;
    ///   otherwise the override entries are prepended ahead of the captured `PATH`.
    /// - Duplicate entries are removed while preserving first occurrence.
    public func applyingPathOverride(
        _ pathOverride: String?,
        homeDirectory: String = NSHomeDirectory()
    ) -> [String: String] {
        var result = values
        guard let rawOverride = pathOverride?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawOverride.isEmpty
        else {
            return result
        }

        let baseEntries = Self.splitPath(values["PATH"])
        let overrideSegments = rawOverride
            .split(separator: ":", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        guard !overrideSegments.isEmpty else { return result }

        let containsBaseToken = overrideSegments.contains { $0 == "$PATH" || $0 == "${PATH}" }
        var combined: [String] = []
        for segment in overrideSegments {
            if segment == "$PATH" || segment == "${PATH}" {
                combined.append(contentsOf: baseEntries)
            } else {
                combined.append(Self.expandTilde(segment, homeDirectory: homeDirectory))
            }
        }
        if !containsBaseToken {
            combined.append(contentsOf: baseEntries)
        }

        result["PATH"] = Self.deduplicatedPath(combined)
        return result
    }

    /// Resolves an executable path against `environment["PATH"]` and an optional `workingDirectory`.
    /// Names containing `/` and relative `PATH` entries are resolved relative to `workingDirectory`
    /// when provided (with leading `~` expanded), always returning an absolute URL when found.
    public static func resolveExecutable(
        named name: String,
        in environment: [String: String],
        workingDirectory: URL? = nil,
        homeDirectory: String = NSHomeDirectory(),
        fileManager: FileManager = .default
    ) -> URL? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.contains("/") {
            let resolved = resolveRelativePath(trimmed, workingDirectory: workingDirectory, homeDirectory: homeDirectory)
            return executableFileURL(atPath: resolved, fileManager: fileManager)
        }

        for dir in splitPath(environment["PATH"]) {
            let resolvedDir = resolveRelativePath(dir, workingDirectory: workingDirectory, homeDirectory: homeDirectory)
            let candidate = (resolvedDir as NSString).appendingPathComponent(trimmed)
            if let url = executableFileURL(atPath: candidate, fileManager: fileManager) {
                return url
            }
        }
        return nil
    }

    // MARK: - Helpers

    private static func fallbackPath(from inheritedPath: String?, homeDirectory: String) -> String {
        let home = homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory
        let preferredUserDirs = [
            "\(home)/.local/bin",
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin"
        ]
        let systemDirs = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let inheritedEntries = splitPath(inheritedPath)
        return deduplicatedPath(preferredUserDirs + inheritedEntries + systemDirs)
    }

    private static func splitPath(_ value: String?) -> [String] {
        guard let value, !value.isEmpty else { return [] }
        return value.split(separator: ":", omittingEmptySubsequences: true).map(String.init)
    }

    private static func deduplicatedPath(_ entries: [String]) -> String {
        var seen: Set<String> = []
        var unique: [String] = []
        for entry in entries where !entry.isEmpty && seen.insert(entry).inserted {
            unique.append(entry)
        }
        return unique.joined(separator: ":")
    }

    private static func expandTilde(_ path: String, homeDirectory: String) -> String {
        let home = homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + String(path.dropFirst()) }
        return path
    }

    private static func resolveRelativePath(
        _ path: String,
        workingDirectory: URL?,
        homeDirectory: String
    ) -> String {
        let expanded = expandTilde(path, homeDirectory: homeDirectory)
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded).standardizedFileURL.path
        }
        if let workingDirectory {
            let joined = (workingDirectory.path as NSString).appendingPathComponent(expanded)
            return URL(fileURLWithPath: joined).standardizedFileURL.path
        }
        return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }

    private static func executableFileURL(atPath path: String, fileManager: FileManager) -> URL? {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory),
              !isDirectory.boolValue,
              fileManager.isExecutableFile(atPath: path)
        else {
            return nil
        }
        return URL(fileURLWithPath: path)
    }

    private static func formattedSeconds(_ seconds: TimeInterval) -> String {
        if seconds.rounded() == seconds {
            return String(Int(seconds))
        }
        return String(format: "%.1f", seconds)
    }
}
