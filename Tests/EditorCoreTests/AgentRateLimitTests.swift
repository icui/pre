import Foundation
import Testing
@testable import EditorCore
@testable import PreAgents

@Suite("Agent Rate Limits & Usage")
struct AgentRateLimitTests {
    private static var fixturesDir: URL {
        URL(filePath: #filePath)
            .deletingLastPathComponent()
            .appending(path: "Fixtures/AgentSpike", directoryHint: .isDirectory)
    }

    @Test("Parses Claude recorded rate_limit_event fixtures for 5-hour and weekly usage")
    func claudeRecordedRateLimits() throws {
        let data = try Data(contentsOf: Self.fixturesDir.appending(path: "claude-tool-and-rate-limit.jsonl"))
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")

        var parser = ClaudeStreamEventParser()
        var snapshots: [AgentRateLimitSnapshot] = []
        var warnings: [String] = []
        for line in lines {
            for event in parser.parseStdoutLine(String(line)) {
                switch event {
                case let .rateLimitsReported(snapshot): snapshots.append(snapshot)
                case let .warning(text): warnings.append(text)
                default: break
                }
            }
        }

        #expect(snapshots.count == 2)
        let first = try #require(snapshots.first)
        #expect(first.provider == .claude)
        #expect(first.fiveHour?.usedPercent == 99)
        #expect(first.fiveHour?.status == .warning)
        #expect(first.weekly?.usedPercent == 95)
        #expect(first.weekly?.status == .warning)

        let second = try #require(snapshots.last)
        #expect(second.fiveHour?.usedPercent == 100)
        #expect(second.fiveHour?.status == .rejected)
        #expect(second.weekly?.usedPercent == 95)

        // Existing warning behavior on allowed_warning is preserved.
        #expect(warnings.count == 1)
    }

    @Test("Parses Codex rateLimits response and merges sparse rolling notifications")
    func codexRateLimitsAndMerge() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let full: [String: Any] = [
            "rateLimits": [
                "primary": [
                    "usedPercent": 35,
                    "windowDurationMins": 300,
                    "resetsAt": 1_800_007_200,
                ],
                "secondary": [
                    "usedPercent": 58,
                    "windowDurationMins": 10_080,
                    "resetsAt": 1_800_172_800,
                ],
            ],
        ]
        let parsed = try #require(AgentRateLimitParser.parseCodexEnvelope(full, now: t0))
        #expect(parsed.provider == .codex)
        #expect(parsed.fiveHour?.usedPercent == 35)
        #expect(parsed.fiveHour?.status == .allowed)
        #expect(parsed.weekly?.usedPercent == 58)
        #expect(parsed.compactSummary(at: t0) == "5h 35% · 7d 58%")

        let sparse: [String: Any] = [
            "rateLimits": [
                "primary": [
                    "usedPercent": 88,
                    "windowDurationMins": 300,
                    "resetsAt": 1_800_007_200,
                ],
            ],
        ]
        let update = try #require(AgentRateLimitParser.parseCodexEnvelope(sparse, now: t0.addingTimeInterval(30)))
        let merged = parsed.merging(update)
        #expect(merged.fiveHour?.usedPercent == 88)
        #expect(merged.fiveHour?.status == .warning)
        #expect(merged.weekly?.usedPercent == 58)
        #expect(merged.worstStatus(at: t0) == .warning)
    }

    @Test("Parses recorded Antigravity usage JSON with model groups and epoch-0 reset")
    func antigravityRecordedUsage() throws {
        let data = try Data(contentsOf: Self.fixturesDir.appending(path: "antigravity-live-usage.json"))
        let now = ISO8601DateFormatter().date(from: "2026-12-01T05:49:00Z")!
        let snapshot = try #require(AgentRateLimitParser.parseAntigravityUsageJSON(data, now: now))

        #expect(snapshot.provider == .antigravity)
        #expect(snapshot.groups.count == 2)
        #expect(snapshot.groups[0].name == "Gemini Models")
        #expect(snapshot.groups[0].fiveHour?.usedPercent == 10)
        #expect(snapshot.groups[0].weekly?.usedPercent == 78)
        #expect(snapshot.groups[0].fiveHour?.resetsAt != nil)

        #expect(snapshot.groups[1].name == "Claude and GPT models")
        #expect(snapshot.groups[1].fiveHour?.usedPercent == 0)
        // 1970-01-01T00:00:00Z means no active reset window.
        #expect(snapshot.groups[1].fiveHour?.resetsAt == nil)
        #expect(snapshot.groups[1].weekly?.usedPercent == 69)

        #expect(snapshot.compactSummary(forModel: "gemini-4-neon", at: now) == "5h 10% · 7d 78%")
        #expect(snapshot.compactSummary(forModel: "claude-opus-5-5", at: now) == "5h 0% · 7d 69%")
    }

    @Test("Fetches Codex rate limits over CodexAgentConnection using fake-codex-server")
    func codexConnectionFetchRateLimits() async throws {
        let script = Self.fixturesDir.appending(path: "fake-codex-server.sh").path
        let spec = AgentLaunchSpec.codex(executable: script)
        let connection = CodexAgentConnection(spec: spec, workingDirectory: Self.fixturesDir)
        defer { connection.shutdown() }

        let snapshot = try #require(await connection.fetchRateLimits(timeout: 5))
        #expect(snapshot.provider == .codex)
        #expect(snapshot.fiveHour?.usedPercent == 35)
        #expect(snapshot.weekly?.usedPercent == 58)
    }

    @Test("Parses the recorded Claude get_usage response (utilization 0-100, ISO resets_at)")
    func claudeRecordedGetUsage() throws {
        let data = try Data(contentsOf: Self.fixturesDir.appending(path: "claude-live-get-usage.jsonl"))
        let line = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let response = try #require((line["response"] as? [String: Any])?["response"] as? [String: Any])
        let snapshot = try #require(AgentRateLimitParser.parseClaudeUsageResponse(response))
        #expect(snapshot.provider == .claude)
        #expect(snapshot.fiveHour?.usedPercent == 44)
        #expect(snapshot.weekly?.usedPercent == 5)
        let fiveHourReset = try #require(snapshot.fiveHour?.resetsAt?.timeIntervalSince1970)
        #expect(abs(fiveHourReset - 1_796_113_799.94) < 0.01)
        let weeklyReset = try #require(snapshot.weekly?.resetsAt?.timeIntervalSince1970)
        #expect(abs(weeklyReset - 1_796_684_400.94) < 0.01)
        #expect(AgentRateLimitParser.parseClaudeUsageResponse(["rate_limits_available": false, "rate_limits": NSNull()]) == nil)
    }

    @Test("Fetches Claude usage via ClaudeUsageFetcher using fake-claude-server")
    func claudeFetcherUsesFixture() async throws {
        let script = Self.fixturesDir.appending(path: "fake-claude-server.sh").path
        let (reported, report) = AsyncStream.makeStream(of: [AgentModelOption].self)
        let snapshot = try #require(await ClaudeUsageFetcher.fetch(
            executable: script,
            workingDirectory: Self.fixturesDir,
            timeout: 5,
            onModels: { report.yield($0) }
        ))
        report.finish()
        var models: [AgentModelOption] = []
        for await list in reported { models += list }
        #expect(models == [AgentModelOption(value: "opus", displayName: "Fixture Opus", effortLevels: ["low", "high"])])
        #expect(snapshot.fiveHour?.usedPercent == 44)
        #expect(snapshot.weekly?.usedPercent == 5)
    }

    @Test("Groups the recorded `agy models` list into families with their levels")
    func antigravityModelList() throws {
        let text = try String(contentsOf: Self.fixturesDir.appending(path: "antigravity-live-models.txt"), encoding: .utf8)
        let models = AgentModelOption.antigravityModels(fromList: text)
        #expect(models.map(\.value) == ["default", "gemini-4-neon", "gemini-4-carbon", "gemini-helium", "gemini-4-hydrogen",
                                        "gemini-pro-orchestrator-neon", "gemini-pro-orchestrator", "claude-opus-5-5", "claude-sonnet-5-5"])
        #expect(models[1] == AgentModelOption(value: "gemini-4-neon", displayName: "Gemini Neon",
                                              effortLevels: ["low", "medium", "high", "xhigh"]))
        #expect(models[5] == AgentModelOption(value: "gemini-pro-orchestrator-neon", displayName: "Orchestrator (Neon)"))
        #expect(models[7].effortLevels == ["low", "medium", "high"])
        #expect(AgentModelOption.antigravityModels(fromList: "Please sign in\n").isEmpty)
    }

    @Test("Fetches Antigravity usage via AntigravityUsageFetcher using fake-agy-server")
    func antigravityFetcherUsesFixture() async throws {
        let script = Self.fixturesDir.appending(path: "fake-agy-server.sh").path
        let snapshot = try #require(await AntigravityUsageFetcher.fetch(
            executable: script,
            workingDirectory: Self.fixturesDir,
            timeout: 5
        ))
        #expect(snapshot.provider == .antigravity)
        #expect(snapshot.groups.count == 2)
        #expect(snapshot.fiveHour?.usedPercent == 10)
        #expect(snapshot.weekly?.usedPercent == 78)
    }

    @Test("Formats reset countdowns and marks expired windows without guessing recovery")
    func countdownAndExpiredFormatting() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(AgentRateLimitSnapshot.formatResetCountdown(until: now.addingTimeInterval(-10), from: now) == "Reset")
        #expect(AgentRateLimitSnapshot.formatResetCountdown(until: now.addingTimeInterval(30), from: now) == "in <1m")
        #expect(AgentRateLimitSnapshot.formatResetCountdown(until: now.addingTimeInterval(42 * 60), from: now) == "in 42m")
        #expect(AgentRateLimitSnapshot.formatResetCountdown(until: now.addingTimeInterval(2 * 3600 + 42 * 60), from: now) == "in 2h 42m")
        #expect(AgentRateLimitSnapshot.formatResetCountdown(until: now.addingTimeInterval(2 * 86400 + 19 * 3600), from: now) == "in 2d 19h")

        let snapshot = AgentRateLimitSnapshot(
            provider: .claude,
            fiveHour: AgentRateLimitWindow(usedFraction: 1.0, resetsAt: now.addingTimeInterval(-60), status: .rejected),
            weekly: AgentRateLimitWindow(usedFraction: 0.60, resetsAt: now.addingTimeInterval(86400), status: .allowed),
            updatedAt: now.addingTimeInterval(-600)
        )
        #expect(snapshot.compactSummary(at: now) == "5h — · 7d 60%")
        #expect(snapshot.worstStatus(at: now) == .allowed)
        #expect(snapshot.hasExpiredWindow(at: now))
        #expect(snapshot.upcomingResetDates(after: now) == [now.addingTimeInterval(86400)])
    }

    @Test("Refresh policy updates on chat open when stale or expired, on turn finish when no passive update arrived, and respects cooldowns")
    func refreshPolicyDecisions() {
        let policy = AgentUsageRefreshPolicy(staleInterval: 300, openCooldown: 60, turnCooldown: 10)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fresh = AgentRateLimitSnapshot(
            provider: .codex,
            fiveHour: AgentRateLimitWindow(usedFraction: 0.2, resetsAt: now.addingTimeInterval(3600)),
            weekly: AgentRateLimitWindow(usedFraction: 0.4, resetsAt: now.addingTimeInterval(86400)),
            updatedAt: now.addingTimeInterval(-60)
        )
        let stale = AgentRateLimitSnapshot(
            provider: .codex,
            fiveHour: AgentRateLimitWindow(usedFraction: 0.2, resetsAt: now.addingTimeInterval(3600)),
            updatedAt: now.addingTimeInterval(-600)
        )
        let expired = AgentRateLimitSnapshot(
            provider: .codex,
            fiveHour: AgentRateLimitWindow(usedFraction: 0.9, resetsAt: now.addingTimeInterval(-5)),
            updatedAt: now.addingTimeInterval(-30)
        )

        // Claude reads usage with `get_usage`; Fixture has nothing to read.
        #expect(policy.shouldRefresh(provider: .claude, trigger: .manual, snapshot: nil, lastAttemptAt: nil, isRefreshing: false, now: now))
        #expect(!policy.shouldRefresh(provider: .fixture, trigger: .manual, snapshot: nil, lastAttemptAt: nil, isRefreshing: false, now: now))

        // Chat open: missing, stale, or expired triggers refresh; fresh does not.
        #expect(policy.shouldRefresh(provider: .codex, trigger: .chatOpened, snapshot: nil, lastAttemptAt: nil, isRefreshing: false, now: now))
        #expect(!policy.shouldRefresh(provider: .codex, trigger: .chatOpened, snapshot: fresh, lastAttemptAt: nil, isRefreshing: false, now: now))
        #expect(policy.shouldRefresh(provider: .codex, trigger: .chatOpened, snapshot: stale, lastAttemptAt: nil, isRefreshing: false, now: now))
        #expect(policy.shouldRefresh(provider: .codex, trigger: .chatOpened, snapshot: expired, lastAttemptAt: nil, isRefreshing: false, now: now))
        // Cooldown prevents rapid retries on chat open.
        #expect(!policy.shouldRefresh(provider: .codex, trigger: .chatOpened, snapshot: nil, lastAttemptAt: now.addingTimeInterval(-20), isRefreshing: false, now: now))

        // Turn finished: skip if passive update already arrived during the turn.
        #expect(!policy.shouldRefresh(provider: .codex, trigger: .turnFinished(receivedUsageDuringTurn: true), snapshot: fresh, lastAttemptAt: nil, isRefreshing: false, now: now))
        #expect(policy.shouldRefresh(provider: .antigravity, trigger: .turnFinished(receivedUsageDuringTurn: false), snapshot: fresh, lastAttemptAt: nil, isRefreshing: false, now: now))

        // Manual always refreshes unless already in-flight.
        #expect(policy.shouldRefresh(provider: .codex, trigger: .manual, snapshot: fresh, lastAttemptAt: now, isRefreshing: false, now: now))
        #expect(!policy.shouldRefresh(provider: .codex, trigger: .manual, snapshot: fresh, lastAttemptAt: nil, isRefreshing: true, now: now))
    }

    @Test("Computes window elapsed time and pacing status relative to time progress")
    func windowElapsedAndPace() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let d5 = AgentRateLimitWindow.fiveHourDuration

        // High usage (90%) late in the window (92% elapsed = 24 min left) is on pace.
        let lateWindow = AgentRateLimitWindow(usedFraction: 0.90, resetsAt: now.addingTimeInterval(0.08 * d5))
        let lateElapsed = try #require(lateWindow.elapsedFraction(windowDuration: d5, at: now))
        #expect(abs(lateElapsed - 0.92) < 0.001)
        #expect(lateWindow.pace(windowDuration: d5, at: now) == .onPace)

        // Moderate usage (55%) midway (40% elapsed) is ahead (+15pp -> orange).
        let aheadWindow = AgentRateLimitWindow(usedFraction: 0.55, resetsAt: now.addingTimeInterval(0.60 * d5))
        #expect(aheadWindow.pace(windowDuration: d5, at: now) == .ahead)

        // Heavy burn (65%) early (30% elapsed) is well ahead (+35pp -> red).
        let highWindow = AgentRateLimitWindow(usedFraction: 0.65, resetsAt: now.addingTimeInterval(0.70 * d5))
        #expect(highWindow.pace(windowDuration: d5, at: now) == .high)

        // 100% / rejected is always high regardless of elapsed time.
        let cappedWindow = AgentRateLimitWindow(usedFraction: 1.0, resetsAt: now.addingTimeInterval(0.02 * d5))
        #expect(cappedWindow.pace(windowDuration: d5, at: now) == .high)

        // Expired window returns onPace (UI renders it as reset/dashed).
        let expiredWindow = AgentRateLimitWindow(usedFraction: 0.95, resetsAt: now.addingTimeInterval(-60))
        #expect(expiredWindow.pace(windowDuration: d5, at: now) == .onPace)

        // Without resetsAt, elapsedFraction is nil and pace falls back to status.
        let unknownReset = AgentRateLimitWindow(usedFraction: 0.90, resetsAt: nil)
        #expect(unknownReset.elapsedFraction(windowDuration: d5, at: now) == nil)
        #expect(unknownReset.pace(windowDuration: d5, at: now) == .ahead)
    }
}
