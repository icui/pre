import Foundation
import PreCore
import PreExecution

/// One rate-limit window (for example, 5-hour rolling usage or 7-day weekly usage).
public struct AgentRateLimitWindow: Equatable, Hashable, Codable, Sendable {
    public enum Status: String, Equatable, Hashable, Codable, Sendable {
        case allowed
        case warning
        case rejected
    }

    /// How token usage compares against elapsed time inside this window.
    public enum Pace: Equatable, Hashable, Sendable {
        /// Usage is on or below elapsed time (or within normal tolerance).
        case onPace
        /// Usage is above elapsed time (burning faster than the window refreshes).
        case ahead
        /// Usage is well above elapsed time, or the limit has been reached.
        case high
    }

    public static let fiveHourDuration: TimeInterval = 5 * 3600
    public static let weeklyDuration: TimeInterval = 7 * 86_400

    /// Fraction of the window consumed, clamped to 0.0...1.0 (0 = unused, 1 = limit reached).
    public var usedFraction: Double
    /// When this window resets, if reported and valid (Unix epoch > 0).
    public var resetsAt: Date?
    /// Provider-reported status, or derived from `usedFraction` when absent.
    public var status: Status

    public init(usedFraction: Double, resetsAt: Date? = nil, status: Status? = nil) {
        let clamped = min(max(usedFraction, 0), 1)
        self.usedFraction = clamped
        self.resetsAt = resetsAt.flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }
        self.status = status ?? Self.derivedStatus(for: clamped)
    }

    public static func derivedStatus(for usedFraction: Double) -> Status {
        if usedFraction >= 1.0 { return .rejected }
        if usedFraction >= 0.85 { return .warning }
        return .allowed
    }

    public var usedPercent: Int { Int((usedFraction * 100).rounded()) }
    public var remainingPercent: Int { max(0, 100 - usedPercent) }

    /// Whether `resetsAt` has already passed relative to `now`, meaning the recorded value may be stale.
    public func isExpired(at now: Date = Date()) -> Bool {
        guard let resetsAt else { return false }
        return resetsAt <= now
    }

    /// Fraction of `windowDuration` that has elapsed at `now` (0 = just started, 1 = resetting now).
    /// Returns `nil` when `resetsAt` is unknown or `windowDuration <= 0`.
    public func elapsedFraction(windowDuration: TimeInterval, at now: Date = Date()) -> Double? {
        guard let resetsAt, windowDuration > 0 else { return nil }
        let remaining = resetsAt.timeIntervalSince(now)
        return min(max(1.0 - remaining / windowDuration, 0), 1)
    }

    /// Compares token usage against elapsed time in the window:
    /// - `.high` (red) when limit is reached (`status == .rejected` or `usedFraction >= 1.0`)
    ///   or usage exceeds elapsed time by at least 25 percentage points.
    /// - `.ahead` (orange) when usage exceeds elapsed time by at least 10 percentage points.
    /// - `.onPace` otherwise (or when expired).
    /// Falls back to provider-reported `status` when `resetsAt` is unavailable.
    public func pace(windowDuration: TimeInterval, at now: Date = Date()) -> Pace {
        if isExpired(at: now) { return .onPace }
        if status == .rejected || usedFraction >= 1.0 { return .high }
        guard let elapsed = elapsedFraction(windowDuration: windowDuration, at: now) else {
            switch status {
            case .rejected: return .high
            case .warning: return .ahead
            case .allowed: return .onPace
            }
        }
        let lead = usedFraction - elapsed
        if lead >= 0.25 { return .high }
        if lead >= 0.10 { return .ahead }
        return .onPace
    }
}

/// One quota group (Antigravity separates "Gemini Models" and "Claude and GPT models";
/// Claude Code and Codex have a single unnamed group).
public struct AgentRateLimitGroup: Identifiable, Equatable, Hashable, Codable, Sendable {
    public var id: String
    public var name: String?
    public var fiveHour: AgentRateLimitWindow?
    public var weekly: AgentRateLimitWindow?

    public init(id: String = "default", name: String? = nil,
                fiveHour: AgentRateLimitWindow? = nil, weekly: AgentRateLimitWindow? = nil) {
        self.id = id
        self.name = name
        self.fiveHour = fiveHour
        self.weekly = weekly
    }

    public var hasData: Bool { fiveHour != nil || weekly != nil }
}

/// Latest known 5-hour and weekly rate-limit usage for a chat provider.
public struct AgentRateLimitSnapshot: Equatable, Hashable, Codable, Sendable {
    public var provider: ChatProvider
    /// Primary 5-hour window (the first group's 5-hour window for multi-group providers).
    public var fiveHour: AgentRateLimitWindow?
    /// Primary weekly (7-day) window.
    public var weekly: AgentRateLimitWindow?
    /// Multi-group breakdown when a provider reports separate model pools (for example Antigravity).
    public var groups: [AgentRateLimitGroup]
    /// When this snapshot was captured.
    public var updatedAt: Date

    public init(
        provider: ChatProvider,
        fiveHour: AgentRateLimitWindow? = nil,
        weekly: AgentRateLimitWindow? = nil,
        groups: [AgentRateLimitGroup] = [],
        updatedAt: Date = Date()
    ) {
        self.provider = provider
        self.fiveHour = fiveHour ?? groups.first?.fiveHour
        self.weekly = weekly ?? groups.first?.weekly
        self.groups = groups
        self.updatedAt = updatedAt
    }

    public var hasData: Bool {
        fiveHour != nil || weekly != nil || groups.contains(where: \.hasData)
    }

    /// All groups to display in a detail view (falls back to a single unnamed group from top-level windows).
    public var displayGroups: [AgentRateLimitGroup] {
        if !groups.isEmpty { return groups }
        guard fiveHour != nil || weekly != nil else { return [] }
        return [AgentRateLimitGroup(id: "default", name: nil, fiveHour: fiveHour, weekly: weekly)]
    }

    /// Picks the quota group most relevant to `model` (for example Antigravity's "Claude and GPT models"
    /// when a Claude or GPT model is selected, otherwise the primary group).
    public func primaryGroup(forModel model: String? = nil) -> AgentRateLimitGroup? {
        let all = displayGroups
        guard !all.isEmpty else { return nil }
        if all.count > 1, let model = model?.lowercased(), !model.isEmpty {
            let isThirdParty = model.contains("claude") || model.contains("opus")
                || model.contains("sonnet") || model.contains("haiku") || model.contains("gpt")
            if isThirdParty, let match = all.first(where: { ($0.name ?? "").lowercased().contains("claude") || ($0.name ?? "").lowercased().contains("gpt") }) {
                return match
            }
            if !isThirdParty, let match = all.first(where: { ($0.name ?? "").lowercased().contains("gemini") }) {
                return match
            }
        }
        return all.first
    }

    /// Compact label for the chat composer, e.g. `5h 77% · 7d 60%`.
    /// Expired windows show `—` rather than guessing recovery before a refresh.
    public func compactSummary(forModel model: String? = nil, at now: Date = Date()) -> String? {
        guard let group = primaryGroup(forModel: model) else { return nil }
        var parts: [String] = []
        if let fiveHour = group.fiveHour {
            parts.append(fiveHour.isExpired(at: now) ? "5h —" : "5h \(fiveHour.usedPercent)%")
        }
        if let weekly = group.weekly {
            parts.append(weekly.isExpired(at: now) ? "7d —" : "7d \(weekly.usedPercent)%")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Highest severity among non-expired windows in the primary group for `model`.
    public func worstStatus(forModel model: String? = nil, at now: Date = Date()) -> AgentRateLimitWindow.Status {
        guard let group = primaryGroup(forModel: model) else { return .allowed }
        let active = [group.fiveHour, group.weekly].compactMap { $0 }.filter { !$0.isExpired(at: now) }
        if active.contains(where: { $0.status == .rejected || $0.usedFraction >= 1.0 }) { return .rejected }
        if active.contains(where: { $0.status == .warning || $0.usedFraction >= 0.85 }) { return .warning }
        return .allowed
    }

    /// Whether any recorded window in this snapshot has passed its reset time.
    public func hasExpiredWindow(at now: Date = Date()) -> Bool {
        for group in displayGroups {
            if group.fiveHour?.isExpired(at: now) == true { return true }
            if group.weekly?.isExpired(at: now) == true { return true }
        }
        return false
    }

    /// Future reset timestamps for the primary group (sorted, deduplicated), so UI badges can
    /// schedule an exact redraw when a window expires without polling.
    public func upcomingResetDates(forModel model: String? = nil, after now: Date = Date()) -> [Date] {
        guard let group = primaryGroup(forModel: model) else { return [] }
        return Set([group.fiveHour?.resetsAt, group.weekly?.resetsAt].compactMap { $0 }.filter { $0 > now }).sorted()
    }

    /// Merges a sparse update (such as a rolling notification that only carries one window) into this snapshot.
    public func merging(_ newer: AgentRateLimitSnapshot) -> AgentRateLimitSnapshot {
        guard newer.provider == provider else { return newer }
        if !newer.groups.isEmpty {
            return newer
        }
        return AgentRateLimitSnapshot(
            provider: provider,
            fiveHour: newer.fiveHour ?? fiveHour,
            weekly: newer.weekly ?? weekly,
            groups: groups,
            updatedAt: newer.updatedAt
        )
    }

    /// Formats a human-readable countdown to `resetsAt`, e.g. `in 2h 42m`, `in 2d 19h`, or `Reset`.
    public static func formatResetCountdown(until resetsAt: Date, from now: Date = Date()) -> String {
        let remaining = resetsAt.timeIntervalSince(now)
        if remaining <= 0 { return "Reset" }
        let totalMinutes = Int(remaining / 60)
        if totalMinutes < 1 { return "in <1m" }
        if totalMinutes < 60 { return "in \(totalMinutes)m" }
        let totalHours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if totalHours < 24 {
            return minutes == 0 ? "in \(totalHours)h" : "in \(totalHours)h \(minutes)m"
        }
        let days = totalHours / 24
        let hours = totalHours % 24
        return hours == 0 ? "in \(days)d" : "in \(days)d \(hours)h"
    }
}

/// Parses 5-hour and weekly rate-limit snapshots from Claude Code, Codex, and Antigravity CLI payloads.
public enum AgentRateLimitParser {
    // MARK: Claude Code

    /// Parses a Claude `rate_limit_event` stream-json object.
    /// Reads `rate_limit_info.unifiedWindows.{five_hour, seven_day}` when present, falling back to
    /// the top-level `rateLimitType` / `utilization` / `resetsAt` / `status`.
    public static func parseClaudeRateLimitEvent(_ object: [String: Any], now: Date = Date()) -> AgentRateLimitSnapshot? {
        guard let info = AgentJSON.dict(object, "rate_limit_info") else { return nil }
        var fiveHour: AgentRateLimitWindow?
        var weekly: AgentRateLimitWindow?

        if let unified = AgentJSON.dict(info, "unifiedWindows") {
            if let window = AgentJSON.dict(unified, "five_hour") {
                fiveHour = parseClaudeWindow(window)
            }
            if let window = AgentJSON.dict(unified, "seven_day") {
                weekly = parseClaudeWindow(window)
            }
        }

        if fiveHour == nil && weekly == nil,
           let type = AgentJSON.string(info, "rateLimitType"),
           let window = parseClaudeWindow(info) {
            switch type {
            case "five_hour": fiveHour = window
            case "seven_day": weekly = window
            default: break
            }
        }

        guard fiveHour != nil || weekly != nil else { return nil }
        return AgentRateLimitSnapshot(provider: .claude, fiveHour: fiveHour, weekly: weekly, updatedAt: now)
    }

    /// Parses the `response` of Claude's `get_usage` control request (`claude-live-get-usage.jsonl`):
    /// `rate_limits.{five_hour, seven_day}` with `utilization` 0…100 and ISO 8601 `resets_at`.
    /// Returns nil when `rate_limits_available` is false (API key, Bedrock, Vertex sign-ins).
    public static func parseClaudeUsageResponse(_ response: [String: Any], now: Date = Date()) -> AgentRateLimitSnapshot? {
        guard let limits = AgentJSON.dict(response, "rate_limits") else { return nil }
        func window(_ key: String) -> AgentRateLimitWindow? {
            guard let dict = AgentJSON.dict(limits, key) else { return nil }
            let percent: Double? = AgentJSON.double(dict, "utilization") ?? AgentJSON.int(dict, "utilization").map(Double.init)
            guard let percent else { return nil }
            let fraction = percent / 100.0
            let resetsAt = AgentJSON.string(dict, "resets_at").flatMap(parseISODate)
            let status: AgentRateLimitWindow.Status = fraction >= 1.0 ? .rejected : AgentRateLimitWindow.derivedStatus(for: fraction)
            return AgentRateLimitWindow(usedFraction: fraction, resetsAt: resetsAt, status: status)
        }
        let fiveHour = window("five_hour")
        let weekly = window("seven_day")
        guard fiveHour != nil || weekly != nil else { return nil }
        return AgentRateLimitSnapshot(provider: .claude, fiveHour: fiveHour, weekly: weekly, updatedAt: now)
    }

    /// ISO 8601 with or without fractional seconds; Claude sends microseconds (`…08:29:59.941872+00:00`).
    static func parseISODate(_ string: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: string) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: string) { return date }
        // Trim sub-millisecond digits, which ISO8601DateFormatter may reject.
        if let dot = string.firstIndex(of: "."),
           let end = string[dot...].firstIndex(where: { $0 == "+" || $0 == "-" || $0 == "Z" }) {
            let digits = string[string.index(after: dot)..<end].prefix(3)
            return fractional.date(from: String(string[..<dot]) + "." + digits + String(string[end...]))
        }
        return nil
    }

    private static func parseClaudeWindow(_ dict: [String: Any]) -> AgentRateLimitWindow? {
        let utilization: Double? = AgentJSON.double(dict, "utilization")
            ?? AgentJSON.int(dict, "utilization").map(Double.init)
        guard let utilization else { return nil }
        let resetsAt = AgentJSON.double(dict, "resetsAt").map(Date.init(timeIntervalSince1970:))
            ?? AgentJSON.int(dict, "resetsAt").map { Date(timeIntervalSince1970: TimeInterval($0)) }
        let status: AgentRateLimitWindow.Status? = switch AgentJSON.string(dict, "status") {
        case "rejected": .rejected
        case "allowed_warning": .warning
        case "allowed": .allowed
        default: nil
        }
        return AgentRateLimitWindow(usedFraction: utilization, resetsAt: resetsAt, status: status)
    }

    // MARK: Codex app-server

    /// Parses Codex's `RateLimitSnapshot` object (the value of `rateLimits` in both
    /// `account/rateLimits/read` responses and `account/rateLimits/updated` notifications).
    public static func parseCodexRateLimits(_ rateLimits: [String: Any], now: Date = Date()) -> AgentRateLimitSnapshot? {
        let reached = AgentJSON.string(rateLimits, "rateLimitReachedType") != nil
        var fiveHour: AgentRateLimitWindow?
        var weekly: AgentRateLimitWindow?

        func assign(_ dict: [String: Any], defaultIsFiveHour: Bool) {
            guard let window = parseCodexWindow(dict, reached: reached) else { return }
            if let mins = AgentJSON.int(dict, "windowDurationMins") {
                if mins <= 600 {
                    fiveHour = window
                } else if mins >= 1440 {
                    weekly = window
                } else if defaultIsFiveHour {
                    fiveHour = window
                } else {
                    weekly = window
                }
            } else if defaultIsFiveHour {
                fiveHour = window
            } else {
                weekly = window
            }
        }

        if let primary = AgentJSON.dict(rateLimits, "primary") {
            assign(primary, defaultIsFiveHour: true)
        }
        if let secondary = AgentJSON.dict(rateLimits, "secondary") {
            assign(secondary, defaultIsFiveHour: false)
        }

        guard fiveHour != nil || weekly != nil else { return nil }
        return AgentRateLimitSnapshot(provider: .codex, fiveHour: fiveHour, weekly: weekly, updatedAt: now)
    }

    /// Parses a full Codex `GetAccountRateLimitsResponse` (`result` of `account/rateLimits/read`)
    /// or `AccountRateLimitsUpdatedNotification` (`params` of `account/rateLimits/updated`).
    public static func parseCodexEnvelope(_ envelope: [String: Any], now: Date = Date()) -> AgentRateLimitSnapshot? {
        if let rateLimits = AgentJSON.dict(envelope, "rateLimits"),
           let snapshot = parseCodexRateLimits(rateLimits, now: now) {
            return snapshot
        }
        if let byID = AgentJSON.dict(envelope, "rateLimitsByLimitId") {
            if let codex = AgentJSON.dict(byID, "codex"),
               let snapshot = parseCodexRateLimits(codex, now: now) {
                return snapshot
            }
            for value in byID.values {
                if let dict = value as? [String: Any],
                   let snapshot = parseCodexRateLimits(dict, now: now) {
                    return snapshot
                }
            }
        }
        return nil
    }

    private static func parseCodexWindow(_ dict: [String: Any], reached: Bool) -> AgentRateLimitWindow? {
        let usedPercent: Double? = AgentJSON.int(dict, "usedPercent").map(Double.init)
            ?? AgentJSON.double(dict, "usedPercent")
        guard let usedPercent else { return nil }
        let usedFraction = usedPercent / 100.0
        let resetsAt = AgentJSON.int(dict, "resetsAt").map { Date(timeIntervalSince1970: TimeInterval($0)) }
            ?? AgentJSON.double(dict, "resetsAt").map(Date.init(timeIntervalSince1970:))
        let status: AgentRateLimitWindow.Status = (reached || usedFraction >= 1.0)
            ? .rejected
            : AgentRateLimitWindow.derivedStatus(for: usedFraction)
        return AgentRateLimitWindow(usedFraction: usedFraction, resetsAt: resetsAt, status: status)
    }

    // MARK: Antigravity (`agy -p "/usage" --output-format json`)

    /// Parses the JSON printed by `agy -p "/usage" --output-format json`.
    public static func parseAntigravityUsageJSON(_ data: Data, now: Date = Date()) -> AgentRateLimitSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let command = AgentJSON.dict(root, "command"),
              let payload = AgentJSON.dict(command, "data"),
              let rawGroups = AgentJSON.array(payload, "groups") else {
            return nil
        }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let fractionalFormatter = ISO8601DateFormatter()
        fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        var groups: [AgentRateLimitGroup] = []
        for (index, item) in rawGroups.enumerated() {
            guard let groupDict = item as? [String: Any],
                  let buckets = AgentJSON.array(groupDict, "buckets") else { continue }
            let name = AgentJSON.string(groupDict, "name")
            var fiveHour: AgentRateLimitWindow?
            var weekly: AgentRateLimitWindow?

            for bucketItem in buckets {
                guard let bucket = bucketItem as? [String: Any],
                      let windowKind = AgentJSON.string(bucket, "window") else { continue }
                let remaining: Double? = AgentJSON.double(bucket, "remaining_fraction")
                    ?? AgentJSON.int(bucket, "remaining_fraction").map(Double.init)
                guard let remaining else { continue }
                let usedFraction = min(max(1.0 - remaining, 0), 1)
                let resetString = AgentJSON.string(bucket, "reset_time")
                let resetsAt = resetString.flatMap { fractionalFormatter.date(from: $0) ?? formatter.date(from: $0) }
                let window = AgentRateLimitWindow(usedFraction: usedFraction, resetsAt: resetsAt)
                switch windowKind {
                case "5h", "five_hour": fiveHour = window
                case "weekly", "seven_day": weekly = window
                default: break
                }
            }

            if fiveHour != nil || weekly != nil {
                groups.append(AgentRateLimitGroup(
                    id: name ?? "group-\(index)",
                    name: name,
                    fiveHour: fiveHour,
                    weekly: weekly
                ))
            }
        }

        guard !groups.isEmpty else { return nil }
        return AgentRateLimitSnapshot(
            provider: .antigravity,
            fiveHour: groups.first?.fiveHour,
            weekly: groups.first?.weekly,
            groups: groups,
            updatedAt: now
        )
    }
}

/// When Pre considers running an active usage refresh for a provider.
public enum AgentUsageRefreshTrigger: Equatable, Sendable {
    /// A new chat opened or switched to this provider.
    case chatOpened
    /// A chat turn finished (completed, failed, or cancelled).
    case turnFinished(receivedUsageDuringTurn: Bool)
    /// The user explicitly clicked Refresh.
    case manual
}

/// Decides when to trigger an active CLI usage read so usage stays fresh without unnecessary calls.
public struct AgentUsageRefreshPolicy: Equatable, Sendable {
    /// How old a cached snapshot can be before opening a chat refreshes it (default 5 minutes).
    public var staleInterval: TimeInterval
    /// Minimum time between automatic refreshes on chat open (default 60 seconds).
    public var openCooldown: TimeInterval
    /// Minimum time between automatic post-turn refreshes (default 10 seconds).
    public var turnCooldown: TimeInterval

    public init(staleInterval: TimeInterval = 300, openCooldown: TimeInterval = 60, turnCooldown: TimeInterval = 10) {
        self.staleInterval = staleInterval
        self.openCooldown = openCooldown
        self.turnCooldown = turnCooldown
    }

    public static let `default` = AgentUsageRefreshPolicy()

    /// Whether `provider` supports an active zero-turn usage read without burning model tokens.
    public static func supportsActiveRefresh(_ provider: ChatProvider) -> Bool {
        switch provider {
        case .claude, .codex, .antigravity: true
        case .fixture: false
        }
    }

    public func shouldRefresh(
        provider: ChatProvider,
        trigger: AgentUsageRefreshTrigger,
        snapshot: AgentRateLimitSnapshot?,
        lastAttemptAt: Date?,
        isRefreshing: Bool,
        now: Date = Date()
    ) -> Bool {
        guard Self.supportsActiveRefresh(provider), !isRefreshing else { return false }

        switch trigger {
        case .manual:
            return true
        case let .turnFinished(receivedUsageDuringTurn):
            if receivedUsageDuringTurn { return false }
            if let lastAttemptAt, now.timeIntervalSince(lastAttemptAt) < turnCooldown { return false }
            return true
        case .chatOpened:
            if let lastAttemptAt, now.timeIntervalSince(lastAttemptAt) < openCooldown { return false }
            guard let snapshot else { return true }
            if snapshot.hasExpiredWindow(at: now) { return true }
            return now.timeIntervalSince(snapshot.updatedAt) >= staleInterval
        }
    }
}

/// Runs `agy -p "/usage" --output-format json` (0 turns, 0 tokens) through `ProcessRunner`.
public enum AntigravityUsageFetcher {
    public static func fetch(
        executable: String,
        arguments: [String] = [],
        workingDirectory: URL,
        environment: @escaping @Sendable () async -> [String: String] = { ProcessInfo.processInfo.environment },
        runner: ProcessRunner = .shared,
        timeout: TimeInterval = 15
    ) async -> AgentRateLimitSnapshot? {
        let env = await environment()
        let request = ProcessRequest(
            executable: executable,
            arguments: arguments + ["-p", "/usage", "--output-format", "json"],
            workingDirectory: workingDirectory,
            environment: env
        )
        let result = await runner.run(request, timeout: timeout)
        guard case .exited(0) = result.outcome else { return nil }
        return AgentRateLimitParser.parseAntigravityUsageJSON(result.stdout)
    }
}

/// Reads Claude's plan usage with the `get_usage` control request (0 turns, 0 tokens): launches
/// `claude -p --input-format stream-json --output-format stream-json --verbose`, sends `initialize`
/// and `get_usage` with `skip_behaviors`, and stops the process once the answer arrives. The
/// `initialize` reply lists the installed CLI's models, handed to `onModels` before the usage.
public enum ClaudeUsageFetcher {
    static let requestID = "pre-usage"

    public static func fetch(
        executable: String,
        workingDirectory: URL,
        environment: @escaping @Sendable () async -> [String: String] = { ProcessInfo.processInfo.environment },
        runner: ProcessRunner = .shared,
        timeout: TimeInterval = 15,
        onModels: (@Sendable ([AgentModelOption]) -> Void)? = nil
    ) async -> AgentRateLimitSnapshot? {
        var input = ClaudeControlCodec.initializeRequest(requestID: "pre-usage-init") ?? Data()
        input.append(AgentJSON.encodeLine([
            "type": "control_request",
            "request_id": requestID,
            "request": ["subtype": "get_usage", "skip_behaviors": true]
        ]) ?? Data())
        var request = ProcessRequest(
            executable: executable,
            arguments: ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"],
            workingDirectory: workingDirectory,
            stdin: input,
            terminationGracePeriod: 2
        )
        request.keepsStdinOpen = true

        let state = FetchState()
        return await withCheckedContinuation { continuation in
            state.setContinuation(continuation)
            let run = runner.startRaw(request, environmentProvider: environment, onData: { stream, chunk in
                guard stream == .stdout else { return }
                for line in state.append(chunk) {
                    guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                          AgentJSON.string(object, "type") == "control_response",
                          let response = AgentJSON.dict(object, "response") else { continue }
                    guard AgentJSON.string(response, "request_id") == requestID else {
                        let models = AgentJSON.dict(response, "response").map(AgentModelOption.claudeModels(from:)) ?? []
                        if !models.isEmpty { onModels?(models) }
                        continue
                    }
                    let snapshot = AgentJSON.dict(response, "response").flatMap { AgentRateLimitParser.parseClaudeUsageResponse($0) }
                    state.finish(snapshot)
                    return
                }
            }, onFinished: { _ in
                state.finish(nil)
            })
            state.setRun(run)
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { state.finish(nil) }
        }
    }

    private final class FetchState: @unchecked Sendable {
        private let lock = NSLock()
        private var decoder = LineStreamDecoder()
        private var continuation: CheckedContinuation<AgentRateLimitSnapshot?, Never>?
        private var run: ProcessRun?
        private var done = false

        func setContinuation(_ continuation: CheckedContinuation<AgentRateLimitSnapshot?, Never>) {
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

        func finish(_ snapshot: AgentRateLimitSnapshot?) {
            let (continuation, run) = lock.withLock { () -> (CheckedContinuation<AgentRateLimitSnapshot?, Never>?, ProcessRun?) in
                guard !done else { return (nil, nil) }
                done = true
                defer { self.continuation = nil }
                return (self.continuation, self.run)
            }
            guard let continuation else { return }
            run?.closeStdin()
            run?.cancel()
            continuation.resume(returning: snapshot)
        }
    }
}
