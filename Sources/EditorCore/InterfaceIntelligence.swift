import Foundation

// MARK: - Availability

/// Why Apple's on-device Foundation Model (AFM3) is not currently usable.
public enum InterfaceModelUnavailableReason: Equatable, Hashable, Sendable, Codable {
    case deviceNotEligible
    case appleIntelligenceNotEnabled
    case modelNotReady
    case unsupportedOS
    case other(String)

    public var displayMessage: String {
        switch self {
        case .deviceNotEligible:
            return "This Mac does not support Apple Intelligence."
        case .appleIntelligenceNotEnabled:
            return "Apple Intelligence is turned off in System Settings."
        case .modelNotReady:
            return "On-device model assets are not ready yet."
        case .unsupportedOS:
            return "Requires macOS 26 or later."
        case .other(let detail):
            return detail.isEmpty ? "On-device model is currently unavailable." : detail
        }
    }
}

/// Live availability of on-device interface intelligence (never cached as unavailable for the session).
public enum InterfaceModelAvailability: Equatable, Hashable, Sendable {
    case available(variant: String?, contextSize: Int)
    case disabledInSettings
    case unavailable(InterfaceModelUnavailableReason)

    public var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }

    public var statusSummary: String {
        switch self {
        case let .available(variant, contextSize):
            let name = variant?.isEmpty == false ? variant! : "Apple Foundation Model"
            return "\(name) · Available (\(contextSize) tokens)"
        case .disabledInSettings:
            return "Turned off in Settings"
        case .unavailable(let reason):
            return reason.displayMessage
        }
    }
}

// MARK: - Surface 1: Curated Sidebar Ranking

/// Deterministic signals describing one non-persistent sidebar candidate.
/// Keeps context strictly bounded (metadata and signals only, never file contents).
public struct SidebarRankingCandidate: Equatable, Hashable, Sendable, Codable {
    public let id: SmartEntry.ID
    public let kind: SmartEntry.Kind
    public let title: String
    public let detail: String?
    public let isOpenInMainArea: Bool
    public let isFocusedInMainArea: Bool
    public let isUnsaved: Bool
    public let gitStatus: String?
    /// Monotonic interaction counter from `DynamicSidebarOrder` (higher = more recent).
    public let activityRank: Int
    /// Monotonic edit counter for files (higher = more recently edited; 0 = not edited this session).
    public let editRecencyRank: Int
    /// When this pane was closed from the main area (nil if not recently closed).
    public let closedAt: Date?
    public let buildErrorCount: Int
    public let buildWarningCount: Int
    public let buildTaskLabel: String?
    /// 0-based index for commits (0 = HEAD) or past terminals (0 = newest closed).
    public let sequenceIndex: Int?
    /// Title of the chat whose unreviewed run changed this file (nil if none).
    public let agentChangeChat: String?

    public init(
        id: SmartEntry.ID,
        kind: SmartEntry.Kind,
        title: String,
        detail: String? = nil,
        isOpenInMainArea: Bool = false,
        isFocusedInMainArea: Bool = false,
        isUnsaved: Bool = false,
        gitStatus: String? = nil,
        activityRank: Int = 0,
        editRecencyRank: Int = 0,
        closedAt: Date? = nil,
        buildErrorCount: Int = 0,
        buildWarningCount: Int = 0,
        buildTaskLabel: String? = nil,
        sequenceIndex: Int? = nil,
        agentChangeChat: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.isOpenInMainArea = isOpenInMainArea
        self.isFocusedInMainArea = isFocusedInMainArea
        self.isUnsaved = isUnsaved
        self.gitStatus = gitStatus
        self.activityRank = activityRank
        self.editRecencyRank = editRecencyRank
        self.closedAt = closedAt
        self.buildErrorCount = buildErrorCount
        self.buildWarningCount = buildWarningCount
        self.buildTaskLabel = buildTaskLabel
        self.sequenceIndex = sequenceIndex
        self.agentChangeChat = agentChangeChat
    }
}

/// Request sent to `InterfaceIntelligenceProvider.rankSidebar(_:)`.
public struct SidebarRankingRequest: Equatable, Hashable, Sendable {
    public let workspaceName: String
    public let focusedEntryID: SmartEntry.ID?
    public let focusedEntryTitle: String?
    public let activeBuildErrorCount: Int
    public let mode: DynamicSidebarMode
    public let candidates: [SidebarRankingCandidate]
    public let referenceDate: Date

    public init(
        workspaceName: String,
        focusedEntryID: SmartEntry.ID? = nil,
        focusedEntryTitle: String? = nil,
        activeBuildErrorCount: Int = 0,
        mode: DynamicSidebarMode = .groups,
        candidates: [SidebarRankingCandidate],
        referenceDate: Date = Date()
    ) {
        self.workspaceName = workspaceName
        self.focusedEntryID = focusedEntryID
        self.focusedEntryTitle = focusedEntryTitle
        self.activeBuildErrorCount = activeBuildErrorCount
        self.mode = mode
        self.candidates = candidates
        self.referenceDate = referenceDate
    }

    /// Stable cache key representing the workspace ranking context (ignoring sub-minute clock jitter).
    public var cacheKey: String {
        var parts: [String] = [
            workspaceName,
            focusedEntryID ?? "-",
            "\(activeBuildErrorCount)",
            mode.rawValue
        ]
        for c in candidates {
            let closedBucket = c.closedAt.map { Int(referenceDate.timeIntervalSince($0) / 60.0) } ?? -1
            parts.append([
                c.id,
                c.kind.rawValue,
                c.title,
                c.isOpenInMainArea ? "O" : "-",
                c.isFocusedInMainArea ? "F" : "-",
                c.isUnsaved ? "U" : "-",
                c.gitStatus ?? "-",
                "\(c.activityRank)",
                "\(c.editRecencyRank)",
                "\(closedBucket)",
                "\(c.buildErrorCount):\(c.buildWarningCount)"
            ].joined(separator: "|"))
        }
        return parts.joined(separator: "\n")
    }
}

/// Output of the deterministic curated sidebar ranking.
public struct SidebarRankingResult: Equatable, Sendable {
    /// Strict permutation of the input candidate IDs (highest priority first).
    public let orderedIDs: [SmartEntry.ID]
    /// Crisp one-line reason per candidate ID.
    public let reasons: [SmartEntry.ID: String]

    public init(orderedIDs: [SmartEntry.ID], reasons: [SmartEntry.ID: String]) {
        self.orderedIDs = orderedIDs
        self.reasons = reasons
    }
}

/// Deterministic curated sidebar ranking algorithm (DESIGN.md §Intelligence, PLAN step 16).
/// Always produces explainable scores and one-line reasons; never calls any model.
public enum CuratedSidebarRanker {
    public static func rank(_ request: SidebarRankingRequest) -> SidebarRankingResult {
        guard !request.candidates.isEmpty else {
            return SidebarRankingResult(orderedIDs: [], reasons: [:])
        }

        // Precompute relative rank positions for activity and edit recency so unbounded clocks
        // map onto predictable, bounded signal weights.
        let activeOrder = request.candidates
            .filter { $0.activityRank > 0 }
            .sorted { $0.activityRank > $1.activityRank }
            .map(\.id)
        let activityPosition = Dictionary(uniqueKeysWithValues: activeOrder.enumerated().map { ($1, $0) })

        let editOrder = request.candidates
            .filter { $0.editRecencyRank > 0 }
            .sorted { $0.editRecencyRank > $1.editRecencyRank }
            .map(\.id)
        let editPosition = Dictionary(uniqueKeysWithValues: editOrder.enumerated().map { ($1, $0) })

        struct Scored {
            let candidate: SidebarRankingCandidate
            let originalIndex: Int
            let score: Double
            let reason: String
        }

        let scored: [Scored] = request.candidates.enumerated().map { index, c in
            var score = 0.0
            var primaryReason: (priority: Int, text: String)?

            func noteReason(_ priority: Int, _ text: String) {
                if let current = primaryReason, current.priority >= priority { return }
                primaryReason = (priority, text)
            }

            // 1. Build errors / warnings (highest actionable signal)
            if c.buildErrorCount > 0 {
                score += 80.0 + min(20.0, Double(c.buildErrorCount) * 4.0)
                let word = c.buildErrorCount == 1 ? "build error" : "build errors"
                let suffix = c.buildTaskLabel.map { " · \($0)" } ?? ""
                noteReason(100, "\(c.buildErrorCount) \(word)\(suffix)")
            } else if c.buildWarningCount > 0 {
                score += 32.0 + min(10.0, Double(c.buildWarningCount) * 2.0)
                let word = c.buildWarningCount == 1 ? "build warning" : "build warnings"
                let suffix = c.buildTaskLabel.map { " · \($0)" } ?? ""
                noteReason(70, "\(c.buildWarningCount) \(word)\(suffix)")
            } else if c.kind == .problems && request.activeBuildErrorCount > 0 {
                score += 75.0
                let word = request.activeBuildErrorCount == 1 ? "build error" : "build errors"
                noteReason(95, "\(request.activeBuildErrorCount) active \(word)")
            }

            // 2. Unsaved edits
            if c.isUnsaved {
                score += 62.0
                noteReason(90, "Unsaved edits")
            }

            // 3–4. Recency: edited, focused/open and recently used usually describe the same file,
            // so only the strongest counts; otherwise any recent file would outrank a build error.
            var recency = 0.0

            // 3. Recently edited file
            if let pos = editPosition[c.id] {
                recency = max(recency, max(12.0, 48.0 - Double(pos) * 5.0))
                noteReason(80, "Recently edited")
            }

            // 3b. Changed by an agent run nobody has reviewed yet
            if let chat = c.agentChangeChat {
                score += 44.0
                noteReason(78, "Changed by agent · \(chat)")
            }

            // 4. Focused / open in main area / recent interaction
            if c.isFocusedInMainArea {
                recency = max(recency, 42.0)
                noteReason(60, "Focused in main area")
            } else if c.isOpenInMainArea {
                recency = max(recency, 28.0)
                noteReason(50, "Open in main area")
            }

            if let pos = activityPosition[c.id] {
                recency = max(recency, max(6.0, 34.0 - Double(pos) * 3.0))
                noteReason(45, "Recently used")
            }
            score += recency

            // 5. Git working-tree status: porcelain v2 index+worktree codes such as ".M", "M.",
            // "A.", "UU", or ".?" for untracked files, where "." means unchanged.
            if let status = c.gitStatus?.replacingOccurrences(of: ".", with: ""), !status.isEmpty {
                if status.contains("U") || status == "AA" || status == "DD" {
                    score += 55.0
                    noteReason(88, "Merge conflict")
                } else if status.contains("?") {
                    score += 16.0
                    noteReason(55, "Untracked in Git")
                } else if status.contains("M") {
                    score += 30.0
                    noteReason(65, "Modified in Git")
                } else if status == "A" {
                    score += 24.0
                    noteReason(62, "Staged in Git")
                } else {
                    score += 22.0
                    noteReason(60, "Changed in Git")
                }
            }

            // 6. Recently closed pane
            if let closedAt = c.closedAt {
                let ageSeconds = max(0, request.referenceDate.timeIntervalSince(closedAt))
                let decay = max(4.0, 26.0 - min(22.0, ageSeconds / 120.0))
                score += decay
                noteReason(58, closedAgeLabel(ageSeconds))
            } else if c.kind == .recentlyClosed {
                score += 20.0
                noteReason(58, c.detail ?? "Recently closed")
            }

            // 7. Commits and past terminals
            if c.kind == .commit {
                let idx = c.sequenceIndex ?? index
                score += max(2.0, 12.0 - Double(idx) * 2.0)
                noteReason(30, idx == 0 ? "Latest commit" : "Recent commit")
            } else if c.kind == .terminal && c.id.hasPrefix("terminal-history:") {
                let idx = c.sequenceIndex ?? index
                score += max(2.0, 14.0 - Double(idx) * 2.0)
                noteReason(35, idx == 0 ? "Most recently closed terminal" : "Past terminal")
            }

            let fallbackReason: String = {
                switch c.kind {
                case .file: return "Recent file"
                case .find: return "Workspace search"
                case .settings: return "Workspace & app settings"
                case .problems: return "Build diagnostics"
                case .history: return "Past chats, commits and terminals"
                case .home: return "Workspace overview"
                case .tasksEditor: return "Task configuration"
                default: return c.detail ?? "Recent activity"
                }
            }()

            return Scored(
                candidate: c,
                originalIndex: index,
                score: score,
                reason: primaryReason?.text ?? fallbackReason
            )
        }

        let sorted = scored.sorted { lhs, rhs in
            // Preserve closing order among past terminals (decided 2026-11-24).
            if lhs.candidate.id.hasPrefix("terminal-history:"),
               rhs.candidate.id.hasPrefix("terminal-history:"),
               let lSeq = lhs.candidate.sequenceIndex,
               let rSeq = rhs.candidate.sequenceIndex,
               lSeq != rSeq {
                return lSeq < rSeq
            }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.candidate.activityRank != rhs.candidate.activityRank {
                return lhs.candidate.activityRank > rhs.candidate.activityRank
            }
            return lhs.originalIndex < rhs.originalIndex
        }

        var reasons: [SmartEntry.ID: String] = [:]
        for item in sorted {
            reasons[item.candidate.id] = item.reason
        }
        return SidebarRankingResult(orderedIDs: sorted.map(\.candidate.id), reasons: reasons)
    }

    private static func closedAgeLabel(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return "Closed just now" }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "Closed \(minutes)m ago" }
        let hours = minutes / 60
        return "Closed \(hours)h ago"
    }
}

// MARK: - Surface 2: Unified Input Box Intent Preview

/// Compact command metadata sent to AFM3 (bounded context).
/// Request sent to `InterfaceIntelligenceProvider.suggestSidebarExtras(_:)`: the most recent
/// entries each row limit hides, plus what the person is working on now.
public struct SidebarExtrasRequest: Equatable, Sendable {
    public struct Hidden: Equatable, Sendable {
        public let group: DynamicSidebarGroup
        public let candidate: SidebarRankingCandidate
        /// Optional concrete link to current work (e.g. `"touches: Tasks.swift"` for a hidden commit).
        public let relatedNote: String?

        public init(group: DynamicSidebarGroup, candidate: SidebarRankingCandidate, relatedNote: String? = nil) {
            self.group = group
            self.candidate = candidate
            self.relatedNote = relatedNote
        }
    }

    /// Hidden entries offered per group.
    public static let perGroup = 4

    public let workspaceName: String
    public let focusedEntryTitle: String?
    public let activeBuildErrorCount: Int
    /// Short lines naming the current work (focused pane, files with errors, unsaved or edited files).
    public let currentWork: [String]
    public let hidden: [Hidden]

    public init(workspaceName: String, focusedEntryTitle: String? = nil, activeBuildErrorCount: Int = 0,
                currentWork: [String] = [], hidden: [Hidden]) {
        self.workspaceName = workspaceName
        self.focusedEntryTitle = focusedEntryTitle
        self.activeBuildErrorCount = activeBuildErrorCount
        self.currentWork = currentWork
        self.hidden = hidden
    }

    public var cacheKey: String {
        ([workspaceName, focusedEntryTitle ?? "-", "\(activeBuildErrorCount)"] + currentWork
            + hidden.map { "\($0.group.rawValue)|\($0.candidate.id)|\($0.relatedNote ?? "")" }).joined(separator: "\n")
    }
}

/// Keeps model picks that name a hidden entry, at most one per group, each with a reason.
public enum SidebarExtrasValidator {
    public static func validate(_ picks: [(id: SmartEntry.ID, reason: String)],
                                for request: SidebarExtrasRequest) -> [SmartEntry.ID: String] {
        let groupByID = Dictionary(request.hidden.map { ($0.candidate.id, $0.group) }, uniquingKeysWith: { first, _ in first })
        var usedGroups = Set<DynamicSidebarGroup>()
        var result: [SmartEntry.ID: String] = [:]
        for pick in picks {
            guard let group = groupByID[pick.id], !usedGroups.contains(group) else { continue }
            let reason = sanitizeSingleLine(pick.reason, maxLength: 64)
            guard !reason.isEmpty else { continue }
            usedGroups.insert(group)
            result[pick.id] = reason
        }
        return result
    }
}

public struct IntentCandidateCommand: Equatable, Hashable, Sendable, Codable {
    public let id: String
    public let title: String
    public let category: String

    public init(id: String, title: String, category: String) {
        self.id = id
        self.title = title
        self.category = category
    }
}

/// Compact configured task metadata sent to AFM3.
public struct IntentCandidateTask: Equatable, Hashable, Sendable, Codable {
    public let label: String
    public let source: String
    public let commandPreview: String

    public init(label: String, source: String, commandPreview: String) {
        self.label = label
        self.source = source
        self.commandPreview = commandPreview
    }
}

/// Compact setting schema summary sent to AFM3 (only `proposeChange` settings).
public struct IntentCandidateSetting: Equatable, Hashable, Sendable, Codable {
    public let key: String
    public let title: String
    public let description: String
    public let valueType: String
    public let allowedValues: [String]
    public let currentValue: String
    public let allowsWorkspaceScope: Bool

    public init(
        key: String,
        title: String,
        description: String,
        valueType: String,
        allowedValues: [String] = [],
        currentValue: String,
        allowsWorkspaceScope: Bool
    ) {
        self.key = key
        self.title = title
        self.description = description
        self.valueType = valueType
        self.allowedValues = allowedValues
        self.currentValue = currentValue
        self.allowsWorkspaceScope = allowsWorkspaceScope
    }

    /// Builds bounded setting summaries from `SettingsRegistry`, excluding `readOnly` safeguards.
    public static func from(
        registry: SettingsRegistry,
        resolved: ResolvedSettings
    ) -> [IntentCandidateSetting] {
        registry.descriptors.compactMap { descriptor -> IntentCandidateSetting? in
            guard descriptor.agentPolicy == .proposeChange else { return nil }
            let typeLabel: String
            var allowed: [String] = []
            switch descriptor.valueType {
            case .bool: typeLabel = "bool (true/false)"
            case .int(let min, let max):
                let bounds = [min.map { "min \($0)" }, max.map { "max \($0)" }].compactMap { $0 }.joined(separator: ", ")
                typeLabel = bounds.isEmpty ? "int" : "int (\(bounds))"
            case .double(let min, let max):
                let bounds = [min.map { "min \(Int($0))" }, max.map { "max \(Int($0))" }].compactMap { $0 }.joined(separator: ", ")
                typeLabel = bounds.isEmpty ? "number" : "number (\(bounds))"
            case .string: typeLabel = "string"
            case .enumeration(let options):
                typeLabel = "enum"
                allowed = options.map(\.value)
            case .stringArray, .object, .objectList:
                // Complex structured keys are edited in dedicated UI or JSON rather than single-line intent previews.
                return nil
            }
            return IntentCandidateSetting(
                key: descriptor.key,
                title: descriptor.title,
                description: descriptor.description,
                valueType: typeLabel,
                allowedValues: allowed,
                currentValue: descriptor.format(resolved.resolve(descriptor: descriptor).value),
                allowsWorkspaceScope: descriptor.scope.allowsWorkspace
            )
        }
    }
}

/// An active chat the intent preview may address by its title.
public struct IntentCandidateChat: Equatable, Hashable, Sendable {
    public let id: String
    public let title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

/// Bounded workspace context passed to `InterfaceIntelligenceProvider.classifyIntent(_:)`.
public struct IntentPreviewRequest: Equatable, Hashable, Sendable {
    public let query: String
    public let workspaceName: String?
    public let activeFileName: String?
    public let isGitRepo: Bool
    public let hasGitChanges: Bool
    public let gitBranch: String?
    public let availableCommands: [IntentCandidateCommand]
    public let availableTasks: [IntentCandidateTask]
    public let availableSettings: [IntentCandidateSetting]
    /// Active chats, so a message can go to one of them instead of a new chat.
    public let availableChats: [IntentCandidateChat]

    public init(
        query: String,
        workspaceName: String? = nil,
        activeFileName: String? = nil,
        isGitRepo: Bool = false,
        hasGitChanges: Bool = false,
        gitBranch: String? = nil,
        availableCommands: [IntentCandidateCommand] = [],
        availableTasks: [IntentCandidateTask] = [],
        availableSettings: [IntentCandidateSetting] = [],
        availableChats: [IntentCandidateChat] = []
    ) {
        self.query = query
        self.workspaceName = workspaceName
        self.activeFileName = activeFileName
        self.isGitRepo = isGitRepo
        self.hasGitChanges = hasGitChanges
        self.gitBranch = gitBranch
        self.availableCommands = availableCommands
        self.availableTasks = availableTasks
        self.availableSettings = availableSettings
        self.availableChats = availableChats
    }

    /// Returns true when the query is eligible for free-form intent interpretation.
    /// Explicit prefixes (`$`, `/`, `:`) and bare line numbers force deterministic handling without the model.
    public static func isEligibleFreeFormQuery(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else { return false }
        if trimmed.hasPrefix("$") || trimmed.hasPrefix("/") || trimmed.hasPrefix(":") {
            return false
        }
        if trimmed.first?.isNumber == true, GoToLineTarget.parse(trimmed) != nil {
            return false
        }
        return true
    }

    public var cacheKey: String {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cmdSig = availableCommands.map(\.id).joined(separator: ",")
        let taskSig = availableTasks.map(\.label).joined(separator: ",")
        let chatSig = availableChats.map { $0.id + "=" + $0.title }.joined(separator: ",")
        return [
            normalizedQuery,
            workspaceName ?? "-",
            activeFileName ?? "-",
            isGitRepo ? "git" : "nogit",
            hasGitChanges ? "dirty" : "clean",
            gitBranch ?? "-",
            cmdSig,
            taskSig,
            chatSig
        ].joined(separator: "|")
    }
}

/// Validated action proposed by the unified input box's intent preview.
/// Never executes until the user explicitly confirms.
public enum IntentAction: Equatable, Hashable, Sendable {
    case command(commandID: String, title: String)
    case terminalCommand(command: String)
    case task(label: String)
    case commitMessage(message: String)
    case findInFiles(query: SearchQuery)
    case settingChange(key: String, value: SettingValue, scope: SettingsLayerKind)
    /// A message for a chat: an active one by id, or a new chat when `chatID` is nil.
    case chatMessage(message: String, chatID: String?)
}

/// Interpreted free-form intent displayed in the unified input box's popover sheet for user confirmation.
public struct IntentPreview: Equatable, Hashable, Sendable {
    public let action: IntentAction
    public let title: String
    public let subtitle: String
    public let reason: String
    public let confirmLabel: String
    public let latencyMilliseconds: Double

    public init(
        action: IntentAction,
        title: String,
        subtitle: String,
        reason: String,
        confirmLabel: String = "Confirm",
        latencyMilliseconds: Double = 0
    ) {
        self.action = action
        self.title = title
        self.subtitle = subtitle
        self.reason = reason
        self.confirmLabel = confirmLabel
        self.latencyMilliseconds = latencyMilliseconds
    }
}

/// Unvalidated structured output from a model or fixture before `IntentPreviewValidator` checks it.
public struct RawIntentProposal: Equatable, Hashable, Sendable, Codable {
    public enum Kind: String, Equatable, Hashable, Sendable, Codable, CaseIterable {
        case command
        case terminalCommand
        case task
        case commitMessage
        case findInFiles
        case settingChange
        case chatMessage
        case none
    }

    public let kind: Kind
    /// Command ID (for `.command`), task label (for `.task`), setting key (for `.settingChange`),
    /// or an active chat's title (for `.chatMessage`; empty for a new chat).
    public let targetID: String?
    /// Shell command (for `.terminalCommand`), commit message (for `.commitMessage`),
    /// search pattern (for `.findInFiles`), or serialized setting value (for `.settingChange`);
    /// unused for `.chatMessage`, which always sends the typed text.
    public let payload: String?
    /// Optional include glob when `kind == .findInFiles`.
    public let includeGlob: String?
    /// Optional regex flag when `kind == .findInFiles`.
    public let isRegex: Bool
    /// Optional scope ("global" or "workspace") when `kind == .settingChange`.
    public let settingScope: String?
    /// Short one-line explanation shown in the popover preview.
    public let reason: String

    public init(
        kind: Kind,
        targetID: String? = nil,
        payload: String? = nil,
        includeGlob: String? = nil,
        isRegex: Bool = false,
        settingScope: String? = nil,
        reason: String = ""
    ) {
        self.kind = kind
        self.targetID = targetID
        self.payload = payload
        self.includeGlob = includeGlob
        self.isRegex = isRegex
        self.settingScope = settingScope
        self.reason = reason
    }
}

/// Validates model/fixture intent proposals against real workspace state and `SettingsRegistry`.
/// Guarantees AFM3 can never invent commands, tasks, or edit `readOnly` settings.
public enum IntentPreviewValidator {
    public static func validate(
        _ raw: RawIntentProposal,
        against request: IntentPreviewRequest,
        registry: SettingsRegistry = .builtIn,
        latencyMilliseconds: Double = 0
    ) -> IntentPreview? {
        let reason = sanitizeSingleLine(raw.reason, maxLength: 96)

        switch raw.kind {
        case .none:
            return nil

        case .command:
            let candidateID = (raw.targetID ?? raw.payload ?? "")
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"\'")))
            guard !candidateID.isEmpty,
                  let matched = request.availableCommands.first(where: {
                      $0.id.caseInsensitiveCompare(candidateID) == .orderedSame
                          || $0.title.caseInsensitiveCompare(candidateID) == .orderedSame
                  }) else {
                return nil
            }
            return IntentPreview(
                action: .command(commandID: matched.id, title: matched.title),
                title: matched.title,
                subtitle: "Command · \(matched.category)",
                reason: reason.isEmpty ? "Matches command “\(matched.title)”" : reason,
                confirmLabel: "Run Command",
                latencyMilliseconds: latencyMilliseconds
            )

        case .terminalCommand:
            guard request.workspaceName != nil,
                  let command = raw.payload?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !command.isEmpty,
                  !command.contains("\n") else {
                return nil
            }
            return IntentPreview(
                action: .terminalCommand(command: command),
                title: "Run “\(command)” in Terminal",
                subtitle: "Terminal · \(request.workspaceName ?? "Workspace")",
                reason: reason.isEmpty ? "Runs command in a new terminal" : reason,
                confirmLabel: "Run in Terminal",
                latencyMilliseconds: latencyMilliseconds
            )

        case .task:
            let candidateLabel = (raw.targetID ?? raw.payload ?? "")
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"\'")))
            guard request.workspaceName != nil,
                  !candidateLabel.isEmpty,
                  let task = request.availableTasks.first(where: {
                      $0.label.caseInsensitiveCompare(candidateLabel) == .orderedSame
                          || $0.commandPreview.caseInsensitiveCompare(candidateLabel) == .orderedSame
                  }) else {
                return nil
            }
            return IntentPreview(
                action: .task(label: task.label),
                title: "Run Task “\(task.label)”",
                subtitle: "Task · \(task.source)",
                reason: reason.isEmpty ? "Runs configured task (\(task.commandPreview))" : reason,
                confirmLabel: "Run Task",
                latencyMilliseconds: latencyMilliseconds
            )

        case .commitMessage:
            guard request.isGitRepo,
                  let message = raw.payload?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !message.isEmpty else {
                return nil
            }
            let singleLine = sanitizeSingleLine(message, maxLength: 120)
            guard !singleLine.isEmpty else { return nil }
            let branchNote = request.gitBranch.map { " on \($0)" } ?? ""
            return IntentPreview(
                action: .commitMessage(message: singleLine),
                title: "Prepare Commit “\(singleLine)”",
                subtitle: "Changes · Review & confirm commit\(branchNote)",
                reason: reason.isEmpty ? "Opens Changes with commit message prefilled" : reason,
                confirmLabel: "Open Changes",
                latencyMilliseconds: latencyMilliseconds
            )

        case .findInFiles:
            let rawPayload = raw.payload?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rawTarget = raw.targetID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let pattern: String = {
                if !rawPayload.isEmpty,
                   WorkspaceSearchEngine.looksLikeNaturalLanguageQuery(rawPayload),
                   !rawTarget.isEmpty,
                   !WorkspaceSearchEngine.looksLikeNaturalLanguageQuery(rawTarget) {
                    return rawTarget
                }
                return !rawPayload.isEmpty ? rawPayload : rawTarget
            }()
            guard request.workspaceName != nil, !pattern.isEmpty else {
                return nil
            }
            let isRegex: Bool = {
                guard raw.isRegex else { return false }
                return (try? NSRegularExpression(pattern: pattern)) != nil
            }()
            let globs = (raw.includeGlob.map(SearchQuery.parseGlobs) ?? []).filter { glob in
                let hasWildcard = glob.contains("*") || glob.contains("?") || glob.contains("/")
                return hasWildcard && glob.caseInsensitiveCompare(pattern) != .orderedSame
            }
            let query = SearchQuery(pattern: pattern, isRegex: isRegex, includeGlobs: globs)
            let globSuffix = globs.isEmpty ? "" : " (\(globs.joined(separator: ", ")))"
            return IntentPreview(
                action: .findInFiles(query: query),
                title: "Find “\(pattern)” in Files\(globSuffix)",
                subtitle: "Find in Files · \(request.workspaceName ?? "Workspace")",
                reason: reason.isEmpty ? "Searches workspace files" : reason,
                confirmLabel: "Search Files",
                latencyMilliseconds: latencyMilliseconds
            )

        case .chatMessage:
            // Always the person's own words: the model only picks the chat, it never rewrites the message.
            let message = request.query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !message.isEmpty else { return nil }
            let target = (raw.targetID ?? "")
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"\'")))
            let chat = target.isEmpty ? nil : request.availableChats.first {
                $0.id == target || $0.title.caseInsensitiveCompare(target) == .orderedSame
            }
            let short = sanitizeSingleLine(message, maxLength: 60)
            if let chat {
                return IntentPreview(
                    action: .chatMessage(message: message, chatID: chat.id),
                    title: "Send “\(short)” to \(chat.title)",
                    subtitle: "Chat · \(chat.title)",
                    reason: reason.isEmpty ? "Sends your message to this chat" : reason,
                    confirmLabel: "Send",
                    latencyMilliseconds: latencyMilliseconds
                )
            }
            return IntentPreview(
                action: .chatMessage(message: message, chatID: nil),
                title: "Ask “\(short)” in a New Chat",
                subtitle: "Chat · New",
                reason: reason.isEmpty ? "Starts a chat with your question" : reason,
                confirmLabel: "Ask in Chat",
                latencyMilliseconds: latencyMilliseconds
            )

        case .settingChange:
            guard let rawKey = raw.targetID?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let rawValue = raw.payload?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawKey.isEmpty, !rawValue.isEmpty,
                  let resolvedDescriptor = registry.descriptor(forKey: rawKey),
                  resolvedDescriptor.agentPolicy == .proposeChange else {
                return nil
            }
            // Ensure the setting was among the eligible candidates if candidates were provided.
            if !request.availableSettings.isEmpty,
               !request.availableSettings.contains(where: { $0.key == resolvedDescriptor.key }) {
                return nil
            }
            guard let parsedValue = parseSettingValue(rawValue, for: resolvedDescriptor.valueType),
                  case .success(let validatedValue) = resolvedDescriptor.valueType.validate(parsedValue) else {
                return nil
            }
            let requestedScope: SettingsLayerKind = {
                if raw.settingScope?.lowercased() == "workspace",
                   request.workspaceName != nil,
                   resolvedDescriptor.scope.allowsWorkspace {
                    return .workspace
                }
                return .global
            }()
            let formattedValue = resolvedDescriptor.format(validatedValue)
            let scopeLabel = requestedScope == .workspace ? "Workspace" : "Global"
            return IntentPreview(
                action: .settingChange(key: resolvedDescriptor.key, value: validatedValue, scope: requestedScope),
                title: "Set \(resolvedDescriptor.title) to \(formattedValue)",
                subtitle: "Settings (\(scopeLabel)) · Review before applying",
                reason: reason.isEmpty ? "Opens Settings at \(resolvedDescriptor.key) for confirmation" : reason,
                confirmLabel: "Review in Settings",
                latencyMilliseconds: latencyMilliseconds
            )
        }
    }

    /// Parses a string-serialized value from an LLM into a typed `SettingValue`.
    public static func parseSettingValue(_ raw: String, for type: SettingValueType) -> SettingValue? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let unquoted: String = {
            if trimmed.count >= 2,
               (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\""))
                || (trimmed.hasPrefix("'") && trimmed.hasSuffix("'")) {
                return String(trimmed.dropFirst().dropLast())
            }
            return trimmed
        }()

        switch type {
        case .bool:
            switch unquoted.lowercased() {
            case "true", "yes", "on", "enable", "enabled", "1": return .bool(true)
            case "false", "no", "off", "disable", "disabled", "0": return .bool(false)
            default: return nil
            }
        case .int:
            if let intVal = Int(unquoted) { return .int(intVal) }
            if let dblVal = Double(unquoted), dblVal.isFinite, dblVal.rounded() == dblVal {
                return .int(Int(dblVal))
            }
            return nil
        case .double:
            guard let dblVal = Double(unquoted), dblVal.isFinite else { return nil }
            return .double(dblVal)
        case .string:
            return .string(unquoted)
        case .enumeration(let options):
            if let exact = options.first(where: { $0.value.caseInsensitiveCompare(unquoted) == .orderedSame }) {
                return .string(exact.value)
            }
            if let byLabel = options.first(where: { $0.label.caseInsensitiveCompare(unquoted) == .orderedSame }) {
                return .string(byLabel.value)
            }
            return nil
        case .stringArray, .object, .objectList:
            return nil
        }
    }
}

// MARK: - Surface 3: Find in Files Proposals & Result Reordering

/// Bounded workspace context sent to AFM3 when turning a natural-language question into a Find query.
public struct SearchProposalRequest: Equatable, Hashable, Sendable {
    public let question: String
    public let workspaceName: String
    public let topLevelEntries: [String]
    public let commonExtensions: [String]
    public let respectGitignore: Bool
    /// Real names and files from the workspace that look relevant to the question (per call, not prewarmed).
    public let vocabulary: SearchVocabulary

    public init(
        question: String,
        workspaceName: String,
        topLevelEntries: [String] = [],
        commonExtensions: [String] = [],
        respectGitignore: Bool = true,
        vocabulary: SearchVocabulary = .empty
    ) {
        self.question = question
        self.workspaceName = workspaceName
        self.topLevelEntries = Array(topLevelEntries.prefix(24))
        self.commonExtensions = Array(commonExtensions.prefix(16))
        self.respectGitignore = respectGitignore
        self.vocabulary = vocabulary
    }

    public func with(vocabulary: SearchVocabulary) -> SearchProposalRequest {
        SearchProposalRequest(
            question: question,
            workspaceName: workspaceName,
            topLevelEntries: topLevelEntries,
            commonExtensions: commonExtensions,
            respectGitignore: respectGitignore,
            vocabulary: vocabulary
        )
    }

    public var cacheKey: String {
        [
            question.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            workspaceName,
            topLevelEntries.joined(separator: ","),
            respectGitignore ? "gi" : "nogi",
            vocabulary.cacheKey
        ].joined(separator: "|")
    }
}

/// Validates and cleans search query proposals and multi-clause search plans produced by a model or fixture.
public enum SearchProposalValidator {
    public static func validate(
        question: String,
        pattern rawPattern: String,
        isRegex rawRegex: Bool,
        isCaseSensitive: Bool,
        isWholeWord: Bool,
        symbolsOnly: Bool = false,
        contentScope: SearchContentScope = .all,
        gitScope: SearchGitScope = .all,
        includeGlobs rawInclude: [String],
        excludeGlobs rawExclude: [String],
        respectGitignore: Bool,
        explanation rawExplanation: String
    ) -> SearchQueryProposal? {
        let pattern = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pattern.isEmpty, !pattern.contains("\n") else { return nil }

        // If the model asked for regex, verify it compiles; otherwise fall back to literal.
        let isRegex: Bool
        if rawRegex {
            isRegex = (try? NSRegularExpression(pattern: pattern)) != nil
        } else {
            isRegex = false
        }

        let includeGlobs = rawInclude
            .flatMap(SearchQuery.parseGlobs)
            .filter { !$0.isEmpty }
        let excludeGlobs = rawExclude
            .flatMap(SearchQuery.parseGlobs)
            .filter { !$0.isEmpty }

        let explanation = sanitizeSingleLine(rawExplanation, maxLength: 120)
        let query = SearchQuery(
            pattern: pattern,
            isRegex: isRegex,
            isCaseSensitive: isCaseSensitive,
            isWholeWord: isWholeWord,
            symbolsOnly: symbolsOnly,
            contentScope: contentScope,
            gitScope: gitScope,
            includeGlobs: includeGlobs,
            excludeGlobs: excludeGlobs,
            respectGitignore: respectGitignore
        )
        let clauseTool: SearchPlanClause.ToolKind = symbolsOnly ? .symbol : (isRegex ? .regex : .text)
        let clause = SearchPlanClause(
            tool: clauseTool,
            query: pattern,
            isCaseSensitive: isCaseSensitive,
            isWholeWord: isWholeWord
        )
        return SearchQueryProposal(
            question: question,
            proposedQuery: query,
            clauses: [clause],
            explanation: explanation.isEmpty ? "Suggested structured search" : explanation
        )
    }

    /// Validates a multi-clause search plan (1–4 clauses, deduplicated, regex-checked, bounded).
    public static func validatePlan(
        question: String,
        clauses rawClauses: [SearchPlanClause],
        contentScope: SearchContentScope = .all,
        gitScope: SearchGitScope = .all,
        includeGlobs rawInclude: [String] = [],
        excludeGlobs rawExclude: [String] = [],
        respectGitignore: Bool = true,
        explanation rawExplanation: String
    ) -> SearchQueryProposal? {
        var cleanedClauses: [SearchPlanClause] = []
        var extraIncludeGlobs: [String] = []
        var seen = Set<String>()
        let genericDirs: Set<String> = ["sources", "src", "tests", "test", "docs", "doc", "scripts", "lib", "app"]

        for clause in rawClauses {
            let trimmed = clause.query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.contains("\n") else { continue }
            if clause.tool == .path {
                let bare = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
                if genericDirs.contains(bare) {
                    extraIncludeGlobs.append("\(trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/**")
                    continue
                }
            }
            var effectiveTool = clause.tool
            if effectiveTool == .regex, (try? NSRegularExpression(pattern: trimmed)) == nil {
                effectiveTool = .text
            }
            let dedupKey = "\(effectiveTool.rawValue):\(trimmed.lowercased())"
            guard seen.insert(dedupKey).inserted else { continue }
            cleanedClauses.append(SearchPlanClause(
                tool: effectiveTool,
                query: trimmed,
                isCaseSensitive: clause.isCaseSensitive,
                isWholeWord: clause.isWholeWord
            ))
            if cleanedClauses.count >= 4 { break }
        }

        guard !cleanedClauses.isEmpty else { return nil }

        let includeGlobs = (rawInclude + extraIncludeGlobs)
            .flatMap(SearchQuery.parseGlobs)
            .filter { !$0.isEmpty }
        let excludeGlobs = rawExclude
            .flatMap(SearchQuery.parseGlobs)
            .filter { !$0.isEmpty }

        // Choose the most representative primary clause for the editable single-query bar.
        let primary = cleanedClauses.first(where: { $0.tool == .symbol || $0.tool == .regex || $0.tool == .text })
            ?? cleanedClauses[0]
        let primaryQuery = SearchQuery(
            pattern: primary.query,
            isRegex: primary.tool == .regex,
            isCaseSensitive: primary.isCaseSensitive,
            isWholeWord: primary.isWholeWord,
            symbolsOnly: primary.tool == .symbol,
            contentScope: contentScope,
            gitScope: asksAboutGitChanges(question) ? gitScope : .all,
            includeGlobs: includeGlobs,
            excludeGlobs: excludeGlobs,
            respectGitignore: respectGitignore
        )
        let explanation = sanitizeSingleLine(rawExplanation, maxLength: 120)
        return SearchQueryProposal(
            question: question,
            proposedQuery: primaryQuery,
            clauses: cleanedClauses,
            explanation: explanation.isEmpty ? "Suggested multi-filter search plan" : explanation
        )
    }
}

/// Whether a question is about Git changes, so a model-chosen Git filter is allowed. The model reads
/// "files changed on disk" as "modified in Git" and then finds nothing (live check, 2026-12-04).
func asksAboutGitChanges(_ question: String) -> Bool {
    let words = Set(question.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
    let cues: Set<String> = ["git", "uncommitted", "committed", "commit", "commits", "staged", "unstaged",
                             "modified", "recent", "recently", "diff", "branch", "touched", "my"]
    return !words.isDisjoint(with: cues)
}

// MARK: - Surface 6: Chat Context Picker Suggestions

/// One real candidate attachment offered to AFM3 for ranking in the chat Context picker.
public struct ChatContextCandidate: Equatable, Hashable, Sendable {
    public enum Kind: String, Equatable, Hashable, Sendable, CaseIterable {
        case file
        case selection
        case findResults
        case problems
        case gitChanges
        case terminal
        case build
        case skill
    }

    public let id: String
    public let kind: Kind
    public let title: String
    public let detail: String

    public init(id: String, kind: Kind, title: String, detail: String = "") {
        self.id = id
        self.kind = kind
        self.title = sanitizeSingleLine(title, maxLength: 80)
        self.detail = sanitizeSingleLine(detail, maxLength: 110)
    }
}

/// Bounded request sent to AFM3 to rank existing chat context candidates against the user's draft.
public struct ChatContextSuggestionRequest: Equatable, Hashable, Sendable {
    public let draft: String
    public let candidates: [ChatContextCandidate]

    public init(draft: String, candidates: [ChatContextCandidate]) {
        self.draft = sanitizeSingleLine(draft, maxLength: 320)
        self.candidates = Array(candidates.prefix(24))
    }

    public var cacheKey: String {
        let candidateKey = candidates.map { "\($0.id):\($0.title)" }.joined(separator: ",")
        return "\(draft.lowercased())|\(candidateKey)"
    }
}

/// One validated on-device suggestion for the chat Context picker.
public struct ChatContextSuggestion: Equatable, Hashable, Sendable, Identifiable {
    public var id: String { candidateID }
    public let candidateID: String
    public let reason: String

    public init(candidateID: String, reason: String) {
        self.candidateID = candidateID
        self.reason = reason
    }
}

/// Strict validator ensuring chat context suggestions only reference real candidates and have concise reasons.
public enum ChatContextSuggestionValidator {
    public static func validate(
        _ raw: [(candidateID: String, reason: String)],
        for request: ChatContextSuggestionRequest,
        limit: Int = 3
    ) -> [ChatContextSuggestion] {
        let validIDs = Set(request.candidates.map(\.id))
        var seen = Set<String>()
        var output: [ChatContextSuggestion] = []
        for item in raw {
            guard validIDs.contains(item.candidateID), seen.insert(item.candidateID).inserted else { continue }
            let cleanedReason = sanitizeSingleLine(item.reason, maxLength: 72)
            guard !cleanedReason.isEmpty else { continue }
            output.append(ChatContextSuggestion(candidateID: item.candidateID, reason: cleanedReason))
            if output.count >= limit { break }
        }
        return output
    }
}

public extension WorkspaceSearchEngine {
    /// Fast, deterministic heuristic deciding whether a Find in Files query looks like a
    /// natural-language question (e.g. "where do we parse tasks.json") rather than a code identifier.
    static func looksLikeNaturalLanguageQuery(_ raw: String, isRegex: Bool = false) -> Bool {
        guard !isRegex else { return false }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 10 else { return false }

        let words = trimmed.split(whereSeparator: { $0.isWhitespace }).map { String($0).lowercased() }
        guard words.count >= 3 else { return false }

        if trimmed.hasSuffix("?") { return true }

        let starters: Set<String> = [
            "where", "how", "what", "which", "who", "why", "when",
            "find", "search", "show", "locate", "list", "files", "code", "all"
        ]
        if let first = words.first, starters.contains(first) {
            return true
        }

        // Natural-language phrases with common English connectors (and not code syntax like `func foo(`)
        let hasCodePunctuation = trimmed.contains("{") || trimmed.contains("}")
            || trimmed.contains("->") || trimmed.contains("==") || trimmed.contains("::")
        if hasCodePunctuation { return false }

        let connectors: Set<String> = ["do", "does", "is", "are", "we", "the", "for", "that", "with", "from", "into"]
        let connectorCount = words.filter { connectors.contains($0) }.count
        return words.count >= 4 && connectorCount >= 1
    }
}

// MARK: - Surface 4: Commit Message Generation

/// Compact summary of one file included in a pending commit.
public struct CommitMessageFileSummary: Equatable, Hashable, Sendable {
    public let path: String
    public let status: String
    public let addedLines: Int
    public let removedLines: Int

    public init(path: String, status: String, addedLines: Int = 0, removedLines: Int = 0) {
        self.path = path
        self.status = status
        self.addedLines = addedLines
        self.removedLines = removedLines
    }
}

/// Bounded Git change summary sent to AFM3 to draft a commit message. It leaves out earlier commit
/// subjects: the model copies them instead of describing the diff.
public struct CommitMessageRequest: Equatable, Hashable, Sendable {
    public let branch: String?
    public let files: [CommitMessageFileSummary]
    public let diffExcerpt: String
    public let isAmend: Bool

    public init(
        branch: String? = nil,
        files: [CommitMessageFileSummary],
        diffExcerpt: String,
        isAmend: Bool = false
    ) {
        self.branch = branch
        self.files = files
        self.diffExcerpt = diffExcerpt
        self.isAmend = isAmend
    }

    public var cacheKey: String {
        var parts: [String] = [
            branch ?? "-",
            isAmend ? "amend" : "commit"
        ]
        for file in files {
            parts.append("\(file.status):\(file.path):+\(file.addedLines)-\(file.removedLines)")
        }
        parts.append(diffExcerpt)
        return parts.joined(separator: "\n")
    }
}

/// Allocates a fair per-file character budget across a unified `git diff` so one large or
/// generated file cannot crowd out hunks from other changed files.
public enum CommitDiffBudgeter {
    private static let noisyFileNames: Set<String> = [
        "package.resolved", "package-lock.json", "yarn.lock", "pnpm-lock.yaml",
        "cargo.lock", "podfile.lock", "gemfile.lock", "composer.lock", "poetry.lock"
    ]
    private static let noisySuffixes: [String] = [
        ".min.js", ".min.css", ".svg", ".pbxproj", ".lock"
    ]

    private static func isNoisyPath(_ path: String) -> Bool {
        let lower = path.lowercased()
        let name = (lower as NSString).lastPathComponent
        if noisyFileNames.contains(name) { return true }
        return noisySuffixes.contains { lower.hasSuffix($0) }
    }

    public static func budget(
        _ rawDiff: String,
        maxTotalChars: Int = 6000,
        minPerFileChars: Int = 160
    ) -> String {
        let trimmed = rawDiff.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, maxTotalChars > 0 else { return "" }

        // Split into per-file sections starting at `diff --git ` or `New file `.
        var sections: [(path: String, lines: [Substring])] = []
        var currentPath = ""
        var currentLines: [Substring] = []
        for line in trimmed.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("diff --git ") {
                if !currentLines.isEmpty {
                    sections.append((currentPath, currentLines))
                }
                currentLines = [line]
                // Extract `b/<path>` from `diff --git a/... b/...`.
                if let range = line.range(of: " b/") {
                    currentPath = String(line[range.upperBound...])
                } else {
                    currentPath = String(line)
                }
            } else if line.hasPrefix("New file "), line.hasSuffix(":") {
                if !currentLines.isEmpty {
                    sections.append((currentPath, currentLines))
                }
                currentLines = [line]
                currentPath = String(line.dropFirst("New file ".count).dropLast())
            } else {
                currentLines.append(line)
            }
        }
        if !currentLines.isEmpty {
            sections.append((currentPath, currentLines))
        }
        guard !sections.isEmpty else { return String(trimmed.prefix(maxTotalChars)) }

        let signalSections = sections.filter { !isNoisyPath($0.path) }
        let chosen = signalSections.isEmpty ? sections : signalSections

        // Strip low-signal diff header lines first so water-filling knows each file's real size.
        let cleanedSections: [[Substring]] = chosen.map { section in
            section.lines.filter { line in
                !(line.hasPrefix("index ") || line.hasPrefix("--- ") || line.hasPrefix("+++ "))
            }
        }
        let sectionLengths = cleanedSections.map { lines in
            lines.reduce(0) { $0 + $1.count + 1 }
        }

        // Water-fill budget: short files take only what they need, leaving extra room for larger files.
        var caps = Array(repeating: 0, count: cleanedSections.count)
        let orderBySize = sectionLengths.indices.sorted { sectionLengths[$0] < sectionLengths[$1] }
        var remainingBudget = maxTotalChars
        var remainingCount = orderBySize.count
        for idx in orderBySize {
            let fairShare = max(minPerFileChars, remainingBudget / max(1, remainingCount))
            let allocated = min(sectionLengths[idx], fairShare)
            caps[idx] = allocated
            remainingBudget = max(0, remainingBudget - allocated)
            remainingCount -= 1
        }

        var outputParts: [String] = []
        var used = 0
        for (idx, lines) in cleanedSections.enumerated() {
            let remaining = maxTotalChars - used
            if remaining < 80 { break }
            let fileCap = min(caps[idx], remaining)
            var kept: [Substring] = []
            var fileLen = 0
            var truncatedFile = false
            for line in lines {
                let cost = line.count + 1
                if fileLen + cost > fileCap, !kept.isEmpty {
                    let room = fileCap - fileLen - 1
                    if kept.count == 1, room > 0 {
                        kept.append(line.prefix(room))
                    }
                    truncatedFile = true
                    break
                }
                kept.append(line)
                fileLen += cost
            }
            if truncatedFile {
                kept.append("  [file diff truncated]")
            }
            let block = kept.joined(separator: "\n")
            outputParts.append(block)
            used += block.count + 1
        }
        return outputParts.joined(separator: "\n")
    }
}

/// Normalizes model-generated commit messages into clean Git commit text.
public enum CommitMessageValidator {
    public static func format(subject rawSubject: String, body rawBody: String = "") -> String? {
        var subject = sanitizeSingleLine(rawSubject, maxLength: 100)
        // Strip accidental surrounding quotes or backticks.
        while subject.count >= 2,
              (subject.hasPrefix("\"") && subject.hasSuffix("\""))
                || (subject.hasPrefix("'") && subject.hasSuffix("'"))
                || (subject.hasPrefix("`") && subject.hasSuffix("`")) {
            subject = String(subject.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if subject.hasSuffix("."), !subject.hasSuffix("...") {
            subject = String(subject.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        subject = droppingGenericScope(subject)
        guard !subject.isEmpty else { return nil }

        let cleanedBody = rawBody
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanedBody.isEmpty, cleanedBody != subject {
            return "\(subject)\n\n\(cleanedBody)"
        }
        return subject
    }

    /// Drops a generic ending such as "across multiple files", which AFM3 often adds. Endings that
    /// name something ("across hosts") stay, and so does one that follows only a verb.
    private static func droppingGenericScope(_ subject: String) -> String {
        let pattern = #"\s+(across|throughout)\s+((the|all|multiple|several|various|many|different)\s+)*(files|modules|components|documents|codebase)$"#
        guard let range = subject.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else {
            return subject
        }
        let kept = subject[..<range.lowerBound]
        return kept.contains(" ") ? String(kept) : subject
    }
}

// MARK: - Surface 4b: Pull Request Drafts

/// Bounded summary of a branch sent to AFM3 to draft a pull request title and summary.
public struct PullRequestDraftRequest: Equatable, Hashable, Sendable {
    public let branch: String
    public let base: String
    /// Subjects of the branch's commits since `base`, newest first.
    public let commitSubjects: [String]
    /// The branch's diff stat against `base`.
    public let files: [CommitMessageFileSummary]
    public let contextHint: String?

    public init(branch: String, base: String, commitSubjects: [String], files: [CommitMessageFileSummary],
                contextHint: String? = nil) {
        self.branch = branch
        self.base = base
        self.commitSubjects = commitSubjects
        self.files = files
        let hint = contextHint?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.contextHint = hint?.isEmpty == true ? nil : hint
    }

    public var cacheKey: String {
        ([branch, base, contextHint ?? "-"] + commitSubjects
            + files.map { "\($0.status):\($0.path):+\($0.addedLines)-\($0.removedLines)" })
            .joined(separator: "\n")
    }
}

/// A drafted pull request title and Markdown bullet summary.
public struct PullRequestDraftText: Equatable, Hashable, Sendable {
    public let title: String
    public let body: String

    public init(title: String, body: String) {
        self.title = title
        self.body = body
    }
}

public enum PullRequestDraftValidator {
    public static let maxBullets = 6

    /// Cleans the model's title and bullets; nil without a usable title.
    public static func format(title rawTitle: String, bullets rawBullets: [String]) -> PullRequestDraftText? {
        guard let title = CommitMessageValidator.format(subject: rawTitle) else { return nil }
        var seen = Set<String>()
        let bullets = rawBullets.compactMap { raw -> String? in
            var line = sanitizeSingleLine(raw, maxLength: 160)
            while let first = line.first, "-*•".contains(first) {
                line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            guard !line.isEmpty, line.lowercased() != title.lowercased(), seen.insert(line.lowercased()).inserted else { return nil }
            return "- " + line
        }.prefix(maxBullets)
        return PullRequestDraftText(title: title, body: bullets.joined(separator: "\n"))
    }
}

// MARK: - Surface 5: Chat Titles

/// A chat's first exchange, bounded, sent to AFM3 once to name the chat.
public struct ChatTitleRequest: Equatable, Hashable, Sendable {
    public static let messageLimit = 1_200
    public static let replyLimit = 1_200

    public let firstMessage: String
    public let attachmentTitles: [String]
    public let replyExcerpt: String
    public let editedFiles: [String]

    public init(firstMessage: String, attachmentTitles: [String] = [], replyExcerpt: String = "", editedFiles: [String] = []) {
        self.firstMessage = String(firstMessage.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.messageLimit))
        self.attachmentTitles = Array(attachmentTitles.prefix(6))
        self.replyExcerpt = String(replyExcerpt.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.replyLimit))
        self.editedFiles = Array(editedFiles.prefix(8))
    }

    public var cacheKey: String {
        ([firstMessage, replyExcerpt] + attachmentTitles + editedFiles).joined(separator: "\n\u{1F}")
    }
}

/// Cleans a model-written chat title: one line, no quotes or trailing period, 2–40 characters.
public enum ChatTitleValidator {
    public static let maxLength = 40

    public static func format(_ raw: String) -> String? {
        var title = sanitizeSingleLine(raw, maxLength: 200)
        let quotes: [(String, String)] = [("\"", "\""), ("'", "'"), ("`", "`"), ("“", "”"), ("‘", "’"), ("*", "*")]
        var stripped = true
        while stripped {
            stripped = false
            for (open, close) in quotes where title.count >= 2 && title.hasPrefix(open) && title.hasSuffix(close) {
                title = String(title.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                stripped = true
            }
        }
        if title.lowercased().hasPrefix("title:") { title = String(title.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
        while let last = title.last, ".!:;,".contains(last) { title.removeLast() }
        guard title.count >= 2, title.lowercased() != "new chat" else { return nil }
        return title.count > maxLength ? ChatSession.title(for: title, limit: maxLength) : title
    }
}

// MARK: - Interface Intelligence Protocol & Non-AFM Implementations

/// Protocol sitting in `EditorCore` behind every interface-intelligence decision.
/// Three implementations:
/// 1. `CuratedInterfaceIntelligence` (deterministic curated algorithm, no model)
/// 2. `AFM3InterfaceIntelligence` (Apple's on-device `FoundationModels` / AFM3)
/// 3. `FixtureInterfaceIntelligence` (recorded outputs for `scripts/test.sh` and UI tests)
public protocol InterfaceIntelligenceProvider: Sendable {
    /// Live availability check (never caches `.unavailable` for the session).
    func availability() -> InterfaceModelAvailability

    /// Picks at most one hidden entry per limited sidebar group worth an extra row, with a reason
    /// (`SidebarExtrasValidator` applied). Returns an empty map when off, unavailable or nothing relates.
    func suggestSidebarExtras(_ request: SidebarExtrasRequest) async -> [SmartEntry.ID: String]

    /// Optionally prewarms the on-device intent classifier session while the user types in the unified input box.
    func prewarmIntentClassifier(for request: IntentPreviewRequest) async

    /// Interprets free-form text in the unified input box into an action preview for user confirmation.
    /// Returns `nil` when off, unavailable, or no confident valid action applies.
    func classifyIntent(_ request: IntentPreviewRequest) async -> IntentPreview?

    /// Optionally prewarms the on-device search-proposal session when Find in Files opens.
    func prewarmSearchProposal(for request: SearchProposalRequest) async

    /// Proposes an editable structured search plan from a natural-language Find in Files question.
    /// Returns `nil` when off or unavailable.
    func proposeSearch(_ request: SearchProposalRequest) async -> SearchQueryProposal?

    /// Ranks existing chat Context picker candidates against the user's draft with short reasons.
    /// Strictly limited to `request.candidates`; returns empty when off or unavailable.
    func suggestChatContext(_ request: ChatContextSuggestionRequest) async -> [ChatContextSuggestion]

    /// Drafts a commit message from bounded Git status and diff excerpts.
    /// Returns `nil` when off, unavailable, or generation fails.
    func generateCommitMessage(_ request: CommitMessageRequest) async -> String?

    /// Answers a question about Pre from the one User Guide section `HelpContextSelector` chose.
    /// Returns `nil` when off, unavailable, or the section doesn't answer it.
    func answerHelpQuestion(_ request: HelpAnswerRequest) async -> HelpAnswer?

    /// Names a chat from its first exchange (`ChatTitleValidator` applied).
    /// Returns `nil` when off, unavailable, or generation fails; the first-line title stays.
    func generateChatTitle(_ request: ChatTitleRequest) async -> String?

    /// Drafts a pull request title and bullet summary from the branch's commits and diff stat.
    func draftPullRequest(_ request: PullRequestDraftRequest) async -> PullRequestDraftText?
    func generateTerminalTitle(commands: String) async -> String?

    /// Summarizes a long or code-heavy chat reply into 1–3 plain spoken sentences for voice mode.
    /// Returns `nil` when off, unavailable, or generation fails; callers fall back deterministically.
    func summarizeVoiceReply(_ request: VoiceReplySummaryRequest) async -> String?
}

public extension InterfaceIntelligenceProvider {
    func suggestSidebarExtras(_ request: SidebarExtrasRequest) async -> [SmartEntry.ID: String] { [:] }
    func prewarmIntentClassifier(for request: IntentPreviewRequest) async {}
    func prewarmSearchProposal(for request: SearchProposalRequest) async {}
    func suggestChatContext(_ request: ChatContextSuggestionRequest) async -> [ChatContextSuggestion] { [] }
    func draftPullRequest(_ request: PullRequestDraftRequest) async -> PullRequestDraftText? { nil }
    func summarizeVoiceReply(_ request: VoiceReplySummaryRequest) async -> String? { nil }
}

/// Deterministic curated-only implementation used when on-device intelligence is turned off
/// or unavailable. Never calls any model; model-only surfaces cleanly return `nil`.
public struct CuratedInterfaceIntelligence: InterfaceIntelligenceProvider {
    private let status: InterfaceModelAvailability

    public init(availability: InterfaceModelAvailability = .disabledInSettings) {
        self.status = availability
    }

    public func availability() -> InterfaceModelAvailability { status }

    public func classifyIntent(_ request: IntentPreviewRequest) async -> IntentPreview? {
        nil
    }

    public func proposeSearch(_ request: SearchProposalRequest) async -> SearchQueryProposal? {
        nil
    }

    public func generateCommitMessage(_ request: CommitMessageRequest) async -> String? {
        nil
    }

    public func answerHelpQuestion(_ request: HelpAnswerRequest) async -> HelpAnswer? {
        nil
    }

    public func generateTerminalTitle(commands: String) async -> String? { nil }

    public func generateChatTitle(_ request: ChatTitleRequest) async -> String? {
        nil
    }
}

/// Recorded-output fixture implementation for `scripts/test.sh` and scripted UI tests.
/// Applies the exact same validation invariants as `AFM3InterfaceIntelligence`.
public struct FixtureInterfaceIntelligence: InterfaceIntelligenceProvider {
    private let status: InterfaceModelAvailability
    private let intentByLowercasedQuery: [String: RawIntentProposal]
    private let defaultIntent: RawIntentProposal?
    private let searchProposalByLowercasedQuestion: [String: SearchQueryProposal]
    private let defaultSearchProposal: SearchQueryProposal?
    private let defaultCommitMessage: String?
    private let defaultPullRequestDraft: PullRequestDraftText?
    private let helpAnswerByLowercasedQuestion: [String: String]
    private let defaultChatTitle: String?
    private let sidebarExtraReason: String?
    private let chatContextSuggestions: [ChatContextSuggestion]
    private let registry: SettingsRegistry
    private let simulatedDelayNanoseconds: UInt64

    public init(
        availability: InterfaceModelAvailability = .available(variant: "Fixture AFM3", contextSize: 8192),
        intentByQuery: [String: RawIntentProposal] = [:],
        defaultIntent: RawIntentProposal? = nil,
        searchProposalByQuestion: [String: SearchQueryProposal] = [:],
        defaultSearchProposal: SearchQueryProposal? = nil,
        defaultCommitMessage: String? = nil,
        defaultPullRequestDraft: PullRequestDraftText? = nil,
        helpAnswerByQuestion: [String: String] = [:],
        defaultChatTitle: String? = nil,
        sidebarExtraReason: String? = nil,
        chatContextSuggestions: [ChatContextSuggestion] = [],
        registry: SettingsRegistry = .builtIn,
        simulatedDelayNanoseconds: UInt64 = 0
    ) {
        self.sidebarExtraReason = sidebarExtraReason
        self.chatContextSuggestions = chatContextSuggestions
        self.status = availability
        var loweredIntents: [String: RawIntentProposal] = [:]
        for (k, v) in intentByQuery {
            loweredIntents[k.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] = v
        }
        self.intentByLowercasedQuery = loweredIntents
        self.defaultIntent = defaultIntent

        var loweredProposals: [String: SearchQueryProposal] = [:]
        for (k, v) in searchProposalByQuestion {
            loweredProposals[k.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] = v
        }
        self.searchProposalByLowercasedQuestion = loweredProposals
        self.defaultSearchProposal = defaultSearchProposal
        self.defaultCommitMessage = defaultCommitMessage
        self.defaultPullRequestDraft = defaultPullRequestDraft
        self.helpAnswerByLowercasedQuestion = Dictionary(
            helpAnswerByQuestion.map { ($0.key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), $0.value) },
            uniquingKeysWith: { first, _ in first })
        self.defaultChatTitle = defaultChatTitle
        self.registry = registry
        self.simulatedDelayNanoseconds = simulatedDelayNanoseconds
    }

    public static func unavailable(_ reason: InterfaceModelUnavailableReason = .appleIntelligenceNotEnabled) -> FixtureInterfaceIntelligence {
        FixtureInterfaceIntelligence(availability: .unavailable(reason))
    }

    public func availability() -> InterfaceModelAvailability { status }

    /// Suggests the first hidden entry of the first group offered, when `sidebarExtraReason` is set.
    public func suggestSidebarExtras(_ request: SidebarExtrasRequest) async -> [SmartEntry.ID: String] {
        guard status.isAvailable, let reason = sidebarExtraReason, let first = request.hidden.first else { return [:] }
        return SidebarExtrasValidator.validate([(first.candidate.id, reason)], for: request)
    }

    public func classifyIntent(_ request: IntentPreviewRequest) async -> IntentPreview? {
        guard status.isAvailable, IntentPreviewRequest.isEligibleFreeFormQuery(request.query) else {
            return nil
        }
        if simulatedDelayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: simulatedDelayNanoseconds)
            if Task.isCancelled { return nil }
        }
        let key = request.query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let raw = intentByLowercasedQuery[key] ?? defaultIntent else { return nil }
        return IntentPreviewValidator.validate(
            raw,
            against: request,
            registry: registry,
            latencyMilliseconds: Double(simulatedDelayNanoseconds) / 1_000_000.0
        )
    }

    public func proposeSearch(_ request: SearchProposalRequest) async -> SearchQueryProposal? {
        guard status.isAvailable else { return nil }
        let trimmed = request.question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if simulatedDelayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: simulatedDelayNanoseconds)
            if Task.isCancelled { return nil }
        }
        let key = trimmed.lowercased()
        guard let scripted = searchProposalByLowercasedQuestion[key] ?? defaultSearchProposal else {
            return nil
        }
        if !scripted.clauses.isEmpty {
            return SearchProposalValidator.validatePlan(
                question: trimmed,
                clauses: scripted.clauses,
                contentScope: scripted.proposedQuery.contentScope,
                gitScope: scripted.proposedQuery.gitScope,
                includeGlobs: scripted.proposedQuery.includeGlobs,
                excludeGlobs: scripted.proposedQuery.excludeGlobs,
                respectGitignore: scripted.proposedQuery.respectGitignore,
                explanation: scripted.explanation
            )
        }
        return SearchProposalValidator.validate(
            question: trimmed,
            pattern: scripted.proposedQuery.pattern,
            isRegex: scripted.proposedQuery.isRegex,
            isCaseSensitive: scripted.proposedQuery.isCaseSensitive,
            isWholeWord: scripted.proposedQuery.isWholeWord,
            symbolsOnly: scripted.proposedQuery.symbolsOnly,
            contentScope: scripted.proposedQuery.contentScope,
            gitScope: scripted.proposedQuery.gitScope,
            includeGlobs: scripted.proposedQuery.includeGlobs,
            excludeGlobs: scripted.proposedQuery.excludeGlobs,
            respectGitignore: scripted.proposedQuery.respectGitignore,
            explanation: scripted.explanation
        )
    }

    public func suggestChatContext(_ request: ChatContextSuggestionRequest) async -> [ChatContextSuggestion] {
        guard status.isAvailable, !request.candidates.isEmpty else { return [] }
        if simulatedDelayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: simulatedDelayNanoseconds)
            if Task.isCancelled { return [] }
        }
        if !chatContextSuggestions.isEmpty {
            return ChatContextSuggestionValidator.validate(
                chatContextSuggestions.map { ($0.candidateID, $0.reason) },
                for: request
            )
        }
        guard let first = request.candidates.first else { return [] }
        return ChatContextSuggestionValidator.validate(
            [(first.id, "Matches your current draft")],
            for: request
        )
    }

    public func generateCommitMessage(_ request: CommitMessageRequest) async -> String? {
        guard status.isAvailable, !request.files.isEmpty || !request.diffExcerpt.isEmpty else {
            return nil
        }
        if simulatedDelayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: simulatedDelayNanoseconds)
            if Task.isCancelled { return nil }
        }
        guard let raw = defaultCommitMessage else { return nil }
        let parts = raw.split(separator: "\n\n", maxSplits: 1, omittingEmptySubsequences: false)
        let subject = String(parts.first ?? "")
        let body = parts.count > 1 ? String(parts[1]) : ""
        return CommitMessageValidator.format(subject: subject, body: body)
    }

    public func draftPullRequest(_ request: PullRequestDraftRequest) async -> PullRequestDraftText? {
        guard status.isAvailable, !request.commitSubjects.isEmpty || !request.files.isEmpty else { return nil }
        if simulatedDelayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: simulatedDelayNanoseconds)
            if Task.isCancelled { return nil }
        }
        guard let draft = defaultPullRequestDraft else { return nil }
        return PullRequestDraftValidator.format(title: draft.title,
                                                bullets: draft.body.split(whereSeparator: \.isNewline).map(String.init))
    }

    public func answerHelpQuestion(_ request: HelpAnswerRequest) async -> HelpAnswer? {
        guard status.isAvailable else { return nil }
        if simulatedDelayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: simulatedDelayNanoseconds)
            if Task.isCancelled { return nil }
        }
        let key = request.question.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let raw = helpAnswerByLowercasedQuestion[key] else { return nil }
        return HelpAnswer.validated(raw, answered: true, for: request)
    }

    public func generateTerminalTitle(commands: String) async -> String? {
        guard status.isAvailable, !commands.isEmpty else { return nil }
        return "Fixture terminal title"
    }

    public func generateChatTitle(_ request: ChatTitleRequest) async -> String? {
        guard status.isAvailable, !request.firstMessage.isEmpty else { return nil }
        if simulatedDelayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: simulatedDelayNanoseconds)
            if Task.isCancelled { return nil }
        }
        return defaultChatTitle.flatMap(ChatTitleValidator.format)
    }

    public func summarizeVoiceReply(_ request: VoiceReplySummaryRequest) async -> String? {
        guard status.isAvailable, !request.replyText.isEmpty else { return nil }
        if simulatedDelayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: simulatedDelayNanoseconds)
            if Task.isCancelled { return nil }
        }
        return VoiceReplyExtraction.deterministicSpokenFallback(from: request.replyText)
    }
}

// MARK: - Helpers

internal func sanitizeSingleLine(_ text: String, maxLength: Int) -> String {
    let single = text
        .replacingOccurrences(of: "\r\n", with: " ")
        .replacingOccurrences(of: "\n", with: " ")
        .replacingOccurrences(of: "\t", with: " ")
        .split(whereSeparator: { $0.isWhitespace })
        .joined(separator: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard single.count > maxLength else { return single }
    return String(single.prefix(max(1, maxLength - 1))).trimmingCharacters(in: .whitespaces) + "…"
}
