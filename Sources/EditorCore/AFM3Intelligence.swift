import Foundation

#if canImport(FoundationModels)
import FoundationModels
#endif

/// Bounded LRU-style cache for greedy AFM3 decisions so identical context yields identical output
/// without re-running on-device inference (DESIGN.md §Intelligence: "Same action, same result").
actor IntelligenceDecisionCache {
    private var sidebarCache: [String: SidebarRankingResult] = [:]
    private var sidebarOrder: [String] = []
    private var intentCache: [String: IntentPreview?] = [:]
    private var intentOrder: [String] = []
    private var proposalCache: [String: SearchQueryProposal?] = [:]
    private var proposalOrder: [String] = []
    private var reorderCache: [String: SearchModelReordering?] = [:]
    private var reorderOrder: [String] = []
    private var commitMessageCache: [String: String?] = [:]
    private var commitMessageOrder: [String] = []
    private let limit: Int

    init(limit: Int = 64) {
        self.limit = max(8, limit)
    }

    func sidebar(for key: String) -> SidebarRankingResult? { sidebarCache[key] }
    func storeSidebar(_ value: SidebarRankingResult, for key: String) {
        store(value, for: key, in: &sidebarCache, order: &sidebarOrder)
    }

    func intent(for key: String) -> (hit: Bool, value: IntentPreview?) {
        guard let value = intentCache[key] else { return (false, nil) }
        return (true, value)
    }
    func storeIntent(_ value: IntentPreview?, for key: String) {
        store(value, for: key, in: &intentCache, order: &intentOrder)
    }

    func proposal(for key: String) -> (hit: Bool, value: SearchQueryProposal?) {
        guard let value = proposalCache[key] else { return (false, nil) }
        return (true, value)
    }
    func storeProposal(_ value: SearchQueryProposal?, for key: String) {
        store(value, for: key, in: &proposalCache, order: &proposalOrder)
    }

    func reorder(for key: String) -> (hit: Bool, value: SearchModelReordering?) {
        guard let value = reorderCache[key] else { return (false, nil) }
        return (true, value)
    }
    func storeReorder(_ value: SearchModelReordering?, for key: String) {
        store(value, for: key, in: &reorderCache, order: &reorderOrder)
    }

    func commitMessage(for key: String) -> (hit: Bool, value: String?) {
        guard let value = commitMessageCache[key] else { return (false, nil) }
        return (true, value)
    }
    func storeCommitMessage(_ value: String?, for key: String) {
        store(value, for: key, in: &commitMessageCache, order: &commitMessageOrder)
    }

    private var helpAnswerCache: [String: HelpAnswer?] = [:]
    private var helpAnswerOrder: [String] = []
    private var chatContextCache: [String: [ChatContextSuggestion]] = [:]
    private var chatContextOrder: [String] = []
    func chatContext(for key: String) -> [ChatContextSuggestion]? { chatContextCache[key] }
    func storeChatContext(_ value: [ChatContextSuggestion], for key: String) {
        store(value, for: key, in: &chatContextCache, order: &chatContextOrder)
    }
    func helpAnswer(for key: String) -> (hit: Bool, value: HelpAnswer?) {
        guard let value = helpAnswerCache[key] else { return (false, nil) }
        return (true, value)
    }
    func storeHelpAnswer(_ value: HelpAnswer?, for key: String) {
        store(value, for: key, in: &helpAnswerCache, order: &helpAnswerOrder)
    }

    func clearAll() {
        sidebarCache.removeAll()
        sidebarOrder.removeAll()
        intentCache.removeAll()
        intentOrder.removeAll()
        proposalCache.removeAll()
        proposalOrder.removeAll()
        reorderCache.removeAll()
        reorderOrder.removeAll()
        commitMessageCache.removeAll()
        commitMessageOrder.removeAll()
        helpAnswerCache.removeAll()
        helpAnswerOrder.removeAll()
    }

    private func store<T>(_ value: T, for key: String, in dict: inout [String: T], order: inout [String]) {
        if let idx = order.firstIndex(of: key) {
            order.remove(at: idx)
        }
        dict[key] = value
        order.append(key)
        while order.count > limit {
            let evicted = order.removeFirst()
            dict.removeValue(forKey: evicted)
        }
    }
}

/// Apple's on-device Foundation Model (AFM3) implementation of `InterfaceIntelligenceProvider`.
/// Strictly on-device (`SystemLanguageModel.default`), greedy decoding, bounded context,
/// guided generation via `DynamicGenerationSchema`, and dynamic availability re-checking.
#if canImport(FoundationModels)
/// Single-shot prewarmed `LanguageModelSession` pool for unified-input intent classification.
/// Warming the static instructions + workspace prefix when the input box opens shaves ~500 ms
/// off on-device AFM3 latency without ever reusing a session after `respond(...)`.
private actor IntentSessionWarmPool {
    private var entry: (prefixKey: String, session: LanguageModelSession)?

    func prewarm(prefixKey: String, instructions: String, promptPrefix: String) {
        if entry?.prefixKey == prefixKey { return }
        let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
        session.prewarm(promptPrefix: Prompt(promptPrefix))
        entry = (prefixKey, session)
    }

    func take(prefixKey: String, instructions: String) -> (session: LanguageModelSession, wasWarm: Bool) {
        if let warm = entry, warm.prefixKey == prefixKey {
            entry = nil
            return (warm.session, true)
        }
        return (LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions), false)
    }

    func clear() {
        entry = nil
    }
}
#endif

public final class AFM3InterfaceIntelligence: InterfaceIntelligenceProvider, @unchecked Sendable {
    public static let shared = AFM3InterfaceIntelligence()

    private let cache = IntelligenceDecisionCache(limit: 64)
    #if canImport(FoundationModels)
    private let intentWarmPool = IntentSessionWarmPool()
    private let searchProposalWarmPool = IntentSessionWarmPool()
    #endif
    private let registry: SettingsRegistry
    private let debugLog: (@Sendable (String) -> Void)?

    public init(
        registry: SettingsRegistry = .builtIn,
        debugLog: (@Sendable (String) -> Void)? = nil
    ) {
        self.registry = registry
        self.debugLog = debugLog
    }

    public func clearCache() async {
        await cache.clearAll()
        #if canImport(FoundationModels)
        await intentWarmPool.clear()
        await searchProposalWarmPool.clear()
        #endif
    }

    /// Re-checks `SystemLanguageModel.default.availability` dynamically; never caches unavailable.
    public func availability() -> InterfaceModelAvailability {
        #if canImport(FoundationModels)
        let model = SystemLanguageModel.default
        switch model.availability {
        case .available:
            let variantName: String?
            if #available(macOS 27, *) {
                variantName = model.variant.displayName
            } else {
                variantName = "AFM 3"
            }
            return .available(variant: variantName, contextSize: model.contextSize)
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return .unavailable(.deviceNotEligible)
            case .appleIntelligenceNotEnabled:
                return .unavailable(.appleIntelligenceNotEnabled)
            case .modelNotReady:
                return .unavailable(.modelNotReady)
            @unknown default:
                return .unavailable(.other("On-device model is unavailable."))
            }
        }
        #else
        return .unavailable(.unsupportedOS)
        #endif
    }

    // MARK: - Surface 1: Sidebar Smart Boost

    public func rankSidebar(_ request: SidebarRankingRequest) async -> SidebarRankingResult {
        let curated = CuratedSidebarRanker.rank(request)
        guard request.mode != .custom, request.candidates.count >= 2 else {
            return curated
        }
        let status = availability()
        guard case let .available(_, contextSize) = status else {
            return curated
        }

        let cacheKey = request.cacheKey
        if let cached = await cache.sidebar(for: cacheKey) {
            return cached
        }

        #if canImport(FoundationModels)
        let start = ContinuousClock.now
        let maxCandidates = contextSize >= 8192 ? 18 : 12
        let candidateByID = Dictionary(uniqueKeysWithValues: request.candidates.map { ($0.id, $0) })
        let topIDs = Array(curated.orderedIDs.prefix(maxCandidates))
        guard topIDs.count >= 2 else { return curated }

        // Map compact numeric keys ("1"..."N") to entry IDs so the guided schema's enum stays small
        // and immune to special characters or long file paths.
        let slotToID = Dictionary(uniqueKeysWithValues: topIDs.enumerated().map { ("\($0.offset + 1)", $0.element) })
        let slots = topIDs.indices.map { "\($0 + 1)" }

        var lines: [String] = []
        lines.append("Workspace: \(request.workspaceName)")
        if let focused = request.focusedEntryTitle {
            lines.append("Focused pane: \(focused)")
        }
        if request.activeBuildErrorCount > 0 {
            lines.append("Active build errors: \(request.activeBuildErrorCount)")
        }
        lines.append("Candidates (current curated order):")
        for (idx, id) in topIDs.enumerated() {
            guard let c = candidateByID[id] else { continue }
            var tags: [String] = [c.kind.rawValue]
            if c.isFocusedInMainArea { tags.append("focused") }
            else if c.isOpenInMainArea { tags.append("open") }
            if c.isUnsaved { tags.append("unsaved") }
            if let git = c.gitStatus, !git.isEmpty { tags.append("git:\(git)") }
            if c.buildErrorCount > 0 { tags.append("\(c.buildErrorCount) errors") }
            if c.buildWarningCount > 0 { tags.append("\(c.buildWarningCount) warnings") }
            if c.closedAt != nil { tags.append("recently-closed") }
            if c.editRecencyRank > 0 { tags.append("edited") }
            if c.agentChangeChat != nil { tags.append("changed by agent, unreviewed") }
            let detail = c.detail.map { " (\($0))" } ?? ""
            let curatedReason = curated.reasons[id] ?? ""
            lines.append("[\(idx + 1)] \(c.title)\(detail) | \(tags.joined(separator: ", ")) | \(curatedReason)")
        }
        let prompt = lines.joined(separator: "\n")

        do {
            let slotSchema = DynamicGenerationSchema(
                name: "CandidateSlot",
                description: "Candidate number from the list",
                anyOf: slots
            )
            let itemSchema = DynamicGenerationSchema(
                name: "RankedItem",
                properties: [
                    DynamicGenerationSchema.Property(name: "slot", description: "Candidate number", schema: slotSchema),
                    DynamicGenerationSchema.Property(name: "reason", description: "Short 2 to 6 word reason", schema: DynamicGenerationSchema(type: String.self))
                ]
            )
            let rootSchema = DynamicGenerationSchema(
                name: "SidebarBoost",
                description: "Reordered top sidebar entries for immediate developer relevance",
                properties: [
                    DynamicGenerationSchema.Property(
                        name: "items",
                        description: "Up to 6 most relevant candidates in priority order",
                        schema: DynamicGenerationSchema(arrayOf: itemSchema, minimumElements: 1, maximumElements: min(6, slots.count))
                    )
                ]
            )
            let schema = try GenerationSchema(root: rootSchema, dependencies: [])
            let session = LanguageModelSession(
                model: SystemLanguageModel.default,
                instructions: """
                You rank non-persistent sidebar entries for a macOS code editor.
                Return the most relevant items first (build errors, unsaved files, focused pane, modified files, recently closed panes).
                Only pick candidate numbers from the provided list.
                Base each item's reason strictly on that item's own tags (never say "Focused pane" unless that item has the "focused" tag). Keep each reason under 6 words.
                """
            )
            let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 220)
            let response = try await session.respond(to: prompt, schema: schema, options: options)
            guard !Task.isCancelled else { return curated }

            let rawItems = try response.content.value([GeneratedContent].self, forProperty: "items")
            var orderedIDs: [SmartEntry.ID] = []
            var reasons: [SmartEntry.ID: String] = [:]
            for item in rawItems {
                if let slot = try? item.value(String.self, forProperty: "slot"),
                   let id = slotToID[slot] {
                    orderedIDs.append(id)
                    if let reason = try? item.value(String.self, forProperty: "reason") {
                        let cleaned = sanitizeSingleLine(reason, maxLength: 64)
                        if !cleaned.isEmpty { reasons[id] = cleaned }
                    }
                }
            }
            let elapsedMs = elapsedMilliseconds(since: start)
            let boosted = CuratedSidebarRanker.applyModelBoost(
                orderedIDs: orderedIDs,
                reasons: reasons,
                to: curated,
                latencyMilliseconds: elapsedMs
            )
            await cache.storeSidebar(boosted, for: cacheKey)
            log("sidebarBoost candidates=\(topIDs.count) reordered=\(orderedIDs.count) ms=\(String(format: "%.1f", elapsedMs))")
            return boosted
        } catch {
            log("sidebarBoost fallback error=\(error.localizedDescription)")
            return curated
        }
        #else
        return curated
        #endif
    }

    // MARK: - Surface 1b: Sidebar Extra Entries

    public func suggestSidebarExtras(_ request: SidebarExtrasRequest) async -> [SmartEntry.ID: String] {
        guard !request.hidden.isEmpty, availability().isAvailable else { return [:] }
        #if canImport(FoundationModels)
        let start = ContinuousClock.now
        let slots = request.hidden.indices.map { "\($0 + 1)" }
        var lines: [String] = ["Workspace: \(request.workspaceName)"]
        if let focused = request.focusedEntryTitle { lines.append("Focused pane: \(focused)") }
        if request.activeBuildErrorCount > 0 { lines.append("Active build errors: \(request.activeBuildErrorCount)") }
        if !request.currentWork.isEmpty {
            lines.append("Current work:")
            lines += request.currentWork.map { "- \($0)" }
        }
        lines.append("Hidden entries:")
        for (index, hidden) in request.hidden.enumerated() {
            let c = hidden.candidate
            var tags: [String] = []
            if let git = c.gitStatus, !git.isEmpty { tags.append("git:\(git)") }
            if c.buildWarningCount > 0 { tags.append("\(c.buildWarningCount) warnings") }
            if c.closedAt != nil { tags.append("recently-closed") }
            let detail = c.detail.map { " (\($0))" } ?? ""
            let tagText = tags.isEmpty ? "" : " | " + tags.joined(separator: ", ")
            lines.append("[\(index + 1)] \(hidden.group.rawValue): \(c.title)\(detail)\(tagText)")
        }
        let groupCount = Set(request.hidden.map(\.group)).count
        do {
            let slotSchema = DynamicGenerationSchema(name: "HiddenSlot", description: "Hidden entry number", anyOf: slots)
            let itemSchema = DynamicGenerationSchema(
                name: "ExtraEntry",
                properties: [
                    DynamicGenerationSchema.Property(name: "slot", description: "Hidden entry number", schema: slotSchema),
                    DynamicGenerationSchema.Property(name: "reason", description: "How it relates to the current work, 2 to 6 words",
                                                     schema: DynamicGenerationSchema(type: String.self))
                ]
            )
            let rootSchema = DynamicGenerationSchema(
                name: "SidebarExtras",
                description: "Hidden entries clearly related to the current work",
                properties: [
                    DynamicGenerationSchema.Property(
                        name: "items",
                        description: "At most one entry per group; empty when none clearly relates",
                        schema: DynamicGenerationSchema(arrayOf: itemSchema, minimumElements: 0, maximumElements: groupCount)
                    )
                ]
            )
            let schema = try GenerationSchema(root: rootSchema, dependencies: [])
            let session = LanguageModelSession(
                model: SystemLanguageModel.default,
                instructions: """
                A macOS code editor's sidebar hides older entries in each group. Pick hidden entries that clearly relate to the current work, \
                for example a commit or past terminal about a file with errors, or a file named in the focused chat.
                Pick at most one entry per group and return no items when nothing clearly relates. Only use numbers from the list.
                Base each reason on the entry's own title and the current work. Keep reasons under 6 words.
                """
            )
            let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 160)
            let response = try await session.respond(to: lines.joined(separator: "\n"), schema: schema, options: options)
            guard !Task.isCancelled else { return [:] }
            let rawItems = try response.content.value([GeneratedContent].self, forProperty: "items")
            var picks: [(id: SmartEntry.ID, reason: String)] = []
            for item in rawItems {
                guard let slot = try? item.value(String.self, forProperty: "slot"),
                      let index = Int(slot), request.hidden.indices.contains(index - 1) else { continue }
                picks.append((request.hidden[index - 1].candidate.id, (try? item.value(String.self, forProperty: "reason")) ?? ""))
            }
            let extras = SidebarExtrasValidator.validate(picks, for: request)
            log("sidebarExtras hidden=\(request.hidden.count) picked=\(extras.count) ms=\(String(format: "%.1f", elapsedMilliseconds(since: start)))")
            return extras
        } catch {
            log("sidebarExtras fallback error=\(error.localizedDescription)")
            return [:]
        }
        #else
        return [:]
        #endif
    }

    // MARK: - Surface 2: Unified Input Intent Preview

    private static let intentClassificationInstructions = """
    Classify the developer's User input into ONE proposed action for confirmation.
    For questions about using Pre, choose the command to read the matching help topic. For requests to perform an action, choose the action itself.
    Match the User input directly — never invent an unrelated action:
    1. commitMessage: when User input starts with "commit" or asks to commit with a message -> kind=commitMessage, payload=clean commit subject (without the word "commit").
    2. task: when User input asks to build, test, or run one of the listed Tasks -> kind=task, targetID=EXACT task label from Tasks (e.g. "Build Pre").
    3. settingChange: when User input asks to change a listed Editable setting (font size, word wrap, tab width, theme, etc.) -> kind=settingChange, targetID=EXACT key from Editable settings, payload=new value (true/false, number, or enum). If the requested setting is NOT listed in Editable settings, return kind=none.
    4. command: when User input asks to open or perform a listed Command (e.g. "open settings" -> targetID="settings") -> kind=command, targetID=EXACT id from Commands.
    5. findInFiles: when User input asks where/how something is defined or used in the codebase -> kind=findInFiles, targetID="", payload=short code term or filename (e.g. "tasks.json", never the full English question), includeGlob=optional wildcard glob like "*.swift" or "".
    6. terminalCommand: when User input asks to run a shell command in terminal (e.g. "list files in terminal" -> payload="ls -la") -> kind=terminalCommand, payload=exact matching single-line shell command.
    7. chatMessage: when User input is a question or asks for an explanation, review or advice that no rule above performs (e.g. "why does the parser skip empty lines", "explain the retry logic") -> kind=chatMessage, targetID=EXACT title from Chats when the input continues or names that chat, otherwise "", payload="".
    8. none: for greetings, unclear text, or requests targeting unlisted settings/commands -> kind=none.
    Never invent command IDs, task labels, or setting keys.
    """

    private func stableIntentPrefix(for request: IntentPreviewRequest) -> String {
        let selectedTasks = Array(request.availableTasks.prefix(10))
        var lines: [String] = []
        lines.append("Workspace: \(request.workspaceName ?? "none")")
        if let activeFile = request.activeFileName {
            lines.append("Active file: \(activeFile)")
        }
        if request.isGitRepo {
            let branch = request.gitBranch ?? "HEAD"
            lines.append("Git: branch \(branch), uncommitted changes=\(request.hasGitChanges ? "yes" : "no")")
        }
        if !selectedTasks.isEmpty {
            lines.append("Tasks (use exact label as targetID):")
            for task in selectedTasks {
                lines.append("- \(task.label): \(task.commandPreview)")
            }
        }
        return lines.joined(separator: "\n")
    }

    public func prewarmIntentClassifier(for request: IntentPreviewRequest) async {
        guard availability().isAvailable else { return }
        #if canImport(FoundationModels)
        let prefix = stableIntentPrefix(for: request)
        await intentWarmPool.prewarm(
            prefixKey: prefix,
            instructions: Self.intentClassificationInstructions,
            promptPrefix: prefix
        )
        #endif
    }

    public func classifyIntent(_ request: IntentPreviewRequest) async -> IntentPreview? {
        guard IntentPreviewRequest.isEligibleFreeFormQuery(request.query) else { return nil }
        let status = availability()
        guard case let .available(_, contextSize) = status else { return nil }

        let cacheKey = request.cacheKey
        let cached = await cache.intent(for: cacheKey)
        if cached.hit { return cached.value }

        #if canImport(FoundationModels)
        let start = ContinuousClock.now
        let trimmedQuery = request.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let commandLimit = contextSize >= 8192 ? 16 : 12
        let settingLimit = contextSize >= 8192 ? 12 : 8

        let words = trimmedQuery.lowercased()
        let asksForInstructions = ["how do i ", "how can i ", "how to ", "show me how to ", "help ",
                                   "open help ", "show help "].contains(where: words.hasPrefix)
        let helpTopics = request.availableCommands.filter { $0.id.hasPrefix(GuideTopic.commandPrefix) }
        let readingHelp = asksForInstructions && !helpTopics.isEmpty
        let selectedCommands = selectRelevantCommands(readingHelp ? helpTopics : request.availableCommands,
                                                     for: trimmedQuery, limit: commandLimit)
        let selectedSettings = selectRelevantSettings(request.availableSettings, for: trimmedQuery, limit: settingLimit)
        let selectedTasks = Array(request.availableTasks.prefix(10))

        var allowedKinds = [
            RawIntentProposal.Kind.command.rawValue,
            RawIntentProposal.Kind.settingChange.rawValue,
            RawIntentProposal.Kind.none.rawValue
        ]
        if request.workspaceName != nil {
            allowedKinds.append(RawIntentProposal.Kind.terminalCommand.rawValue)
            allowedKinds.append(RawIntentProposal.Kind.findInFiles.rawValue)
            if !selectedTasks.isEmpty {
                allowedKinds.append(RawIntentProposal.Kind.task.rawValue)
            }
        }
        if request.isGitRepo {
            allowedKinds.append(RawIntentProposal.Kind.commitMessage.rawValue)
        }
        allowedKinds.append(RawIntentProposal.Kind.chatMessage.rawValue)
        let selectedChats = Array(request.availableChats.prefix(6))

        if readingHelp {
            allowedKinds = [RawIntentProposal.Kind.command.rawValue, RawIntentProposal.Kind.none.rawValue]
        }
        let stablePrefix = readingHelp ? "Select a Pre User Guide article." : stableIntentPrefix(for: request)
        var promptLines: [String] = [stablePrefix]
        if !selectedCommands.isEmpty {
            promptLines.append("Commands (use exact id as targetID):")
            for cmd in selectedCommands {
                promptLines.append("- \(cmd.id): \(cmd.title)")
            }
        }
        if !readingHelp && !selectedSettings.isEmpty {
            promptLines.append("Editable settings (use exact key as targetID):")
            for s in selectedSettings {
                let choices = s.allowedValues.isEmpty ? s.valueType : "enum[\(s.allowedValues.joined(separator: ","))]"
                promptLines.append("- \(s.key): \(s.title) (\(choices), current=\(s.currentValue))")
            }
        }
        if !readingHelp && !selectedChats.isEmpty {
            promptLines.append("Chats (use exact title as targetID):")
            for chat in selectedChats {
                promptLines.append("- \(chat.title)")
            }
        }
        promptLines.append("")
        promptLines.append("User input: \"\(trimmedQuery)\"")

        let prompt = promptLines.joined(separator: "\n")

        do {
            let kindSchema = DynamicGenerationSchema(
                name: "IntentKind",
                description: "The user's intended action kind",
                anyOf: allowedKinds
            )
            let targetSchema = readingHelp
                ? DynamicGenerationSchema(name: "HelpTopicID", anyOf: selectedCommands.map(\.id) + [""])
                : DynamicGenerationSchema(type: String.self)
            let scopeSchema = DynamicGenerationSchema(
                name: "SettingScopeChoice",
                description: "Setting scope",
                anyOf: ["global", "workspace"]
            )
            // Compact 5-field schema: IntentPreviewValidator synthesizes crisp deterministic reasons,
            // saving ~350-450 ms of token generation per on-device call.
            let rootSchema = DynamicGenerationSchema(
                name: "IntentClassification",
                description: "Classified user intent for confirmation before acting",
                properties: [
                    DynamicGenerationSchema.Property(name: "kind", description: "Action kind or none if unclear", schema: kindSchema),
                    DynamicGenerationSchema.Property(name: "targetID", description: "Exact command id, task label, setting key, or chat title; empty string if not applicable", schema: targetSchema),
                    DynamicGenerationSchema.Property(name: "payload", description: "Shell command, commit message, search pattern, or setting value; empty string if not applicable", schema: DynamicGenerationSchema(type: String.self)),
                    DynamicGenerationSchema.Property(name: "includeGlob", description: "Optional file glob for findInFiles (e.g. *.swift) or empty string", schema: DynamicGenerationSchema(type: String.self)),
                    DynamicGenerationSchema.Property(name: "settingScope", description: "global or workspace for settingChange", schema: scopeSchema)
                ]
            )
            let schema = try GenerationSchema(root: rootSchema, dependencies: [])
            let (session, wasWarm) = await intentWarmPool.take(
                prefixKey: stablePrefix,
                instructions: readingHelp
                    ? "Route a reader to a manual article. Return kind=command and its exact targetID for the topic that covers the question. Settings covers editor preferences such as fonts. Use kind=none only if the question is unrelated to the available topics. Leave payload and includeGlob empty."
                    : Self.intentClassificationInstructions
            )
            let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 110)
            let response = try await session.respond(to: prompt, schema: schema, options: options)
            guard !Task.isCancelled else { return nil }

            let content = response.content
            let kindStr = (try? content.value(String.self, forProperty: "kind")) ?? "none"
            let kind = RawIntentProposal.Kind(rawValue: kindStr) ?? .none
            let targetID = (try? content.value(String.self, forProperty: "targetID"))
            let payload = (try? content.value(String.self, forProperty: "payload"))
            let includeGlob = (try? content.value(String.self, forProperty: "includeGlob"))
            let settingScope = (try? content.value(String.self, forProperty: "settingScope"))

            let elapsedMs = elapsedMilliseconds(since: start)
            let raw = RawIntentProposal(
                kind: kind,
                targetID: targetID?.isEmpty == true ? nil : targetID,
                payload: payload?.isEmpty == true ? nil : payload,
                includeGlob: includeGlob?.isEmpty == true ? nil : includeGlob,
                isRegex: false,
                settingScope: settingScope,
                reason: ""
            )
            let validated = IntentPreviewValidator.validate(
                raw,
                against: request,
                registry: registry,
                latencyMilliseconds: elapsedMs
            )
            await cache.storeIntent(validated, for: cacheKey)
            log("classifyIntent query=\"\(trimmedQuery)\" warm=\(wasWarm) kind=\(kind.rawValue) target=\(raw.targetID ?? "-") payload=\(raw.payload ?? "-") valid=\(validated != nil) ms=\(String(format: "%.1f", elapsedMs))")
            return validated
        } catch {
            log("classifyIntent error=\(error.localizedDescription)")
            return nil
        }
        #else
        return nil
        #endif
    }

    // MARK: - Surface 3a: Find in Files Multi-Filter Search Plan

    private static let searchProposalInstructions = """
    Convert a developer's natural-language question about a codebase into a fast, grounded local search plan with 1 to 4 clauses.
    Never return the English question verbatim as a literal phrase.
    Choose the best tool for each clause:
    - "symbol": declaration/definition name or short alternation (e.g. "SwipeTracker" or "parseTasks|TasksFile")
    - "path": specific filename or feature keywords (e.g. "sidebar swipe" or "Tasks.swift"), never a bare top-level folder like "Sources/"
    - "coOccurring": 2 or 3 space-separated terms that must all appear in the same file (e.g. "swipe close sidebar")
    - "text": exact literal identifier, string, or filename (e.g. "tasks.json")
    - "regex": concise regular expression only when alternation or pattern matching genuinely helps
    Prefer combining 2–3 complementary clauses (such as a "symbol" or "coOccurring" clause plus a "path" clause) instead of one fragile regex.
    Set contentScope to "code", "tests", or "docs" when the question targets one area; otherwise "all".
    Set gitScope to "modified" or "recent" only when the user asks about uncommitted or recent changes; otherwise "all".
    When the prompt lists declared names or files from the workspace, they are real: use the ones that fit the question for "symbol" and "path" clauses instead of guessing names, and ignore the ones that don't fit.
    Leave includeGlobs and excludeGlobs empty unless clearly helpful. Keep explanation to one short sentence.
    """

    #if canImport(FoundationModels)
    private static func buildSearchPlanSchema() throws -> GenerationSchema {
        let toolSchema = DynamicGenerationSchema(
            name: "SearchClauseTool",
            description: "Local search filter tool",
            anyOf: SearchPlanClause.ToolKind.allCases.map(\.rawValue)
        )
        let clauseSchema = DynamicGenerationSchema(
            name: "SearchClause",
            properties: [
                DynamicGenerationSchema.Property(name: "tool", description: "Filter tool: symbol, path, coOccurring, text, or regex", schema: toolSchema),
                DynamicGenerationSchema.Property(name: "query", description: "Concise identifier, space-separated terms, path keywords, or short regex", schema: DynamicGenerationSchema(type: String.self))
            ]
        )
        let contentScopeSchema = DynamicGenerationSchema(
            name: "SearchContentScope",
            description: "File category filter",
            anyOf: SearchContentScope.allCases.map(\.rawValue)
        )
        let gitScopeSchema = DynamicGenerationSchema(
            name: "SearchGitScope",
            description: "Git recency filter",
            anyOf: SearchGitScope.allCases.map(\.rawValue)
        )
        let rootSchema = DynamicGenerationSchema(
            name: "SearchPlanProposal",
            description: "Multi-clause workspace search plan proposed from a natural-language question",
            properties: [
                DynamicGenerationSchema.Property(
                    name: "clauses",
                    description: "1 to 4 complementary local search clauses",
                    schema: DynamicGenerationSchema(arrayOf: clauseSchema, minimumElements: 1, maximumElements: 4)
                ),
                DynamicGenerationSchema.Property(name: "contentScope", description: "all, code, tests, or docs", schema: contentScopeSchema),
                DynamicGenerationSchema.Property(name: "gitScope", description: "all, modified, or recent", schema: gitScopeSchema),
                DynamicGenerationSchema.Property(name: "includeGlobs", description: "Comma-separated include globs or empty string", schema: DynamicGenerationSchema(type: String.self)),
                DynamicGenerationSchema.Property(name: "excludeGlobs", description: "Comma-separated exclude globs or empty string", schema: DynamicGenerationSchema(type: String.self)),
                DynamicGenerationSchema.Property(name: "explanation", description: "Short one-line explanation of what this search finds", schema: DynamicGenerationSchema(type: String.self))
            ]
        )
        return try GenerationSchema(root: rootSchema, dependencies: [])
    }

    private static func decodeSearchPlan(
        from content: GeneratedContent,
        question: String,
        respectGitignore: Bool
    ) -> SearchQueryProposal? {
        let rawClauses = (try? content.value([GeneratedContent].self, forProperty: "clauses")) ?? []
        var clauses: [SearchPlanClause] = []
        for item in rawClauses {
            let toolRaw = (try? item.value(String.self, forProperty: "tool")) ?? "text"
            let query = (try? item.value(String.self, forProperty: "query")) ?? ""
            let tool = SearchPlanClause.ToolKind(rawValue: toolRaw) ?? .text
            clauses.append(SearchPlanClause(tool: tool, query: query))
        }
        let scopeRaw = (try? content.value(String.self, forProperty: "contentScope")) ?? "all"
        let gitRaw = (try? content.value(String.self, forProperty: "gitScope")) ?? "all"
        let includeRaw = (try? content.value(String.self, forProperty: "includeGlobs")) ?? ""
        let excludeRaw = (try? content.value(String.self, forProperty: "excludeGlobs")) ?? ""
        let explanation = (try? content.value(String.self, forProperty: "explanation")) ?? ""

        return SearchProposalValidator.validatePlan(
            question: question,
            clauses: clauses,
            contentScope: SearchContentScope(rawValue: scopeRaw) ?? .all,
            gitScope: SearchGitScope(rawValue: gitRaw) ?? .all,
            includeGlobs: includeRaw.isEmpty ? [] : [includeRaw],
            excludeGlobs: excludeRaw.isEmpty ? [] : [excludeRaw],
            respectGitignore: respectGitignore,
            explanation: explanation
        )
    }
    #endif

    private func stableSearchProposalPrefix(for request: SearchProposalRequest) -> String {
        var lines: [String] = [
            "Workspace: \(request.workspaceName)"
        ]
        if !request.topLevelEntries.isEmpty {
            lines.append("Top-level folders/files: \(request.topLevelEntries.joined(separator: ", "))")
        }
        if !request.commonExtensions.isEmpty {
            lines.append("File types present: \(request.commonExtensions.joined(separator: ", "))")
        }
        return lines.joined(separator: "\n")
    }

    public func prewarmSearchProposal(for request: SearchProposalRequest) async {
        guard availability().isAvailable else { return }
        #if canImport(FoundationModels)
        let prefix = stableSearchProposalPrefix(for: request)
        await searchProposalWarmPool.prewarm(
            prefixKey: prefix,
            instructions: Self.searchProposalInstructions,
            promptPrefix: prefix
        )
        #endif
    }

    public func proposeSearch(_ request: SearchProposalRequest) async -> SearchQueryProposal? {
        let trimmed = request.question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let status = availability()
        guard status.isAvailable else { return nil }

        let cacheKey = request.cacheKey
        let cached = await cache.proposal(for: cacheKey)
        if cached.hit { return cached.value }

        #if canImport(FoundationModels)
        let start = ContinuousClock.now
        let stablePrefix = stableSearchProposalPrefix(for: request)
        var promptLines = [stablePrefix, ""]
        promptLines.append(contentsOf: request.vocabulary.promptLines)
        promptLines.append("Question: \(trimmed)")
        let prompt = promptLines.joined(separator: "\n")

        do {
            let schema = try Self.buildSearchPlanSchema()
            let (session, wasWarm) = await searchProposalWarmPool.take(
                prefixKey: stablePrefix,
                instructions: Self.searchProposalInstructions
            )
            let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 220)
            let response = try await session.respond(to: prompt, schema: schema, options: options)
            guard !Task.isCancelled else { return nil }

            let elapsedMs = elapsedMilliseconds(since: start)
            let proposal = Self.decodeSearchPlan(
                from: response.content,
                question: trimmed,
                respectGitignore: request.respectGitignore
            )
            await cache.storeProposal(proposal, for: cacheKey)
            let clauseSummary = proposal?.clauses.map(\.badgeLabel).joined(separator: " | ") ?? "nil"
            log("proposeSearch question=\"\(trimmed)\" warm=\(wasWarm) clauses=[\(clauseSummary)] ms=\(String(format: "%.1f", elapsedMs))")
            return proposal
        } catch {
            log("proposeSearch error=\(error.localizedDescription)")
            return nil
        }
        #else
        return nil
        #endif
    }

    public func refineSearch(_ request: SearchRefinementRequest) async -> SearchQueryProposal? {
        let trimmed = request.question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let status = availability()
        guard case let .available(_, contextSize) = status else { return nil }

        let cacheKey = "refine|\(request.cacheKey)"
        let cached = await cache.proposal(for: cacheKey)
        if cached.hit { return cached.value }

        #if canImport(FoundationModels)
        let start = ContinuousClock.now
        let maxPaths = contextSize >= 8192 ? 40 : 22
        let pathList = request.samplePaths.prefix(maxPaths)
        var lines: [String] = []
        if !pathList.isEmpty {
            lines.append("Workspace file paths (real files):")
            for path in pathList {
                lines.append("  \(path)")
            }
        }
        if !request.previousClauses.isEmpty {
            let prev = request.previousClauses.map { "\($0.tool.rawValue):\($0.query)" }.joined(separator: ", ")
            lines.append("Previous clauses returned too few hits: \(prev)")
        }
        lines.append("Question: \(trimmed)")
        let prompt = lines.joined(separator: "\n")

        do {
            let schema = try Self.buildSearchPlanSchema()
            let session = LanguageModelSession(
                model: SystemLanguageModel.default,
                instructions: """
                The previous search clauses missed. Use the real workspace file paths below to propose 2 to 4 broader, grounded search clauses using vocabulary that actually matches this repository (preferring "path", "coOccurring", "symbol", and simple "text" terms). Never repeat failed clauses unchanged.
                """
            )
            let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 220)
            let response = try await session.respond(to: prompt, schema: schema, options: options)
            guard !Task.isCancelled else { return nil }

            let elapsedMs = elapsedMilliseconds(since: start)
            let proposal = Self.decodeSearchPlan(
                from: response.content,
                question: trimmed,
                respectGitignore: request.respectGitignore
            )
            await cache.storeProposal(proposal, for: cacheKey)
            let clauseSummary = proposal?.clauses.map(\.badgeLabel).joined(separator: " | ") ?? "nil"
            log("refineSearch question=\"\(trimmed)\" clauses=[\(clauseSummary)] ms=\(String(format: "%.1f", elapsedMs))")
            return proposal
        } catch {
            log("refineSearch error=\(error.localizedDescription)")
            return nil
        }
        #else
        return nil
        #endif
    }

    // MARK: - Surface 3b: Find in Files Result Reordering

    public func reorderSearchResults(_ request: SearchReorderRequest) async -> SearchModelReordering? {
        guard request.context.files.count >= 2 else { return nil }
        let status = availability()
        guard case let .available(_, contextSize) = status else { return nil }

        let cacheKey = request.cacheKey
        let cached = await cache.reorder(for: cacheKey)
        if cached.hit { return cached.value }

        #if canImport(FoundationModels)
        let start = ContinuousClock.now
        let maxFiles = contextSize >= 8192 ? 16 : 10
        let maxSamplesPerFile = 3
        let boundedFiles = Array(request.context.files.prefix(maxFiles))
        let slotToFile = Dictionary(uniqueKeysWithValues: boundedFiles.enumerated().map { ("\($0.offset + 1)", $0.element) })
        let slots = boundedFiles.indices.map { "\($0 + 1)" }

        var promptLines: [String] = []
        if let question = request.originalQuestion, !question.isEmpty {
            promptLines.append("Question: \(question)")
        }
        promptLines.append("Search query: \(request.context.query.pattern)")
        promptLines.append("Matched files (snippets are matched lines only):")
        for (idx, file) in boundedFiles.enumerated() {
            promptLines.append("[\(idx + 1)] \(file.relativePath) (\(file.matchCount) matches)")
            for sample in file.sampleLines.prefix(maxSamplesPerFile) {
                let snippet = sanitizeSingleLine(sample.text, maxLength: 96)
                promptLines.append("  L\(sample.line): \(snippet)")
            }
        }
        let prompt = promptLines.joined(separator: "\n")

        do {
            let slotSchema = DynamicGenerationSchema(
                name: "FileSlot",
                description: "Matched file number from the list",
                anyOf: slots
            )
            let rankedFileSchema = DynamicGenerationSchema(
                name: "RankedSearchFile",
                properties: [
                    DynamicGenerationSchema.Property(name: "slot", description: "File number", schema: slotSchema),
                    DynamicGenerationSchema.Property(name: "reason", description: "Short 3 to 9 word reason based only on the matched lines", schema: DynamicGenerationSchema(type: String.self))
                ]
            )
            let rootSchema = DynamicGenerationSchema(
                name: "SearchReordering",
                description: "Matched files ranked from most likely definition/implementation to least relevant",
                properties: [
                    DynamicGenerationSchema.Property(
                        name: "files",
                        description: "Top matched files in relevance order",
                        schema: DynamicGenerationSchema(arrayOf: rankedFileSchema, minimumElements: 1, maximumElements: min(8, slots.count))
                    )
                ]
            )
            let schema = try GenerationSchema(root: rootSchema, dependencies: [])
            let session = LanguageModelSession(
                model: SystemLanguageModel.default,
                instructions: """
                Rank code search result files from most relevant (core implementation or definition) to less relevant (tests, docs, comments, secondary call sites).
                Base each short one-line reason strictly on the provided path and matched lines. Only use file numbers from the list.
                """
            )
            let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 260)
            let response = try await session.respond(to: prompt, schema: schema, options: options)
            guard !Task.isCancelled else { return nil }

            let rawFiles = try response.content.value([GeneratedContent].self, forProperty: "files")
            var orderedKeys: [String] = []
            var reasons: [String: String] = [:]
            var seen = Set<String>()
            for item in rawFiles {
                if let slot = try? item.value(String.self, forProperty: "slot"),
                   let file = slotToFile[slot],
                   seen.insert(file.key).inserted {
                    orderedKeys.append(file.key)
                    if let reason = try? item.value(String.self, forProperty: "reason") {
                        let cleaned = sanitizeSingleLine(reason, maxLength: 88)
                        if !cleaned.isEmpty {
                            reasons[file.key] = cleaned
                        }
                    }
                }
            }
            guard !orderedKeys.isEmpty else {
                await cache.storeReorder(nil, for: cacheKey)
                return nil
            }
            let elapsedMs = elapsedMilliseconds(since: start)
            let result = SearchModelReordering(orderedKeys: orderedKeys, reasons: reasons)
            await cache.storeReorder(result, for: cacheKey)
            log("reorderSearchResults files=\(boundedFiles.count) ranked=\(orderedKeys.count) ms=\(String(format: "%.1f", elapsedMs))")
            return result
        } catch {
            log("reorderSearchResults error=\(error.localizedDescription)")
            return nil
        }
        #else
        return nil
        #endif
    }

    // MARK: - Surface 4: Commit Message Generation

    public func generateCommitMessage(_ request: CommitMessageRequest) async -> String? {
        guard !request.files.isEmpty || !request.diffExcerpt.isEmpty else { return nil }
        let status = availability()
        guard case let .available(_, contextSize) = status else { return nil }

        let cacheKey = request.cacheKey
        let cached = await cache.commitMessage(for: cacheKey)
        if cached.hit { return cached.value }

        #if canImport(FoundationModels)
        let start = ContinuousClock.now
        let maxFiles = contextSize >= 8192 ? 30 : 15
        let maxDiffChars = contextSize >= 8192 ? 6000 : 2500

        var promptLines: [String] = []
        if let branch = request.branch, !branch.isEmpty, branch != "(detached)" {
            promptLines.append("Branch: \(branch)")
        }
        if request.isAmend {
            promptLines.append("Amending last commit: yes")
        }
        if !request.recentCommitSubjects.isEmpty {
            promptLines.append("Recent commit subjects (for style reference):")
            for subject in request.recentCommitSubjects.prefix(5) {
                promptLines.append("- \(sanitizeSingleLine(subject, maxLength: 80))")
            }
        }
        if !request.files.isEmpty {
            promptLines.append("Changed files (\(request.files.count)):")
            for file in request.files.prefix(maxFiles) {
                var statParts: [String] = []
                if file.addedLines > 0 { statParts.append("+\(file.addedLines)") }
                if file.removedLines > 0 { statParts.append("-\(file.removedLines)") }
                let stat = statParts.isEmpty ? "" : " (\(statParts.joined(separator: " ")))"
                promptLines.append("[\(file.status)] \(file.path)\(stat)")
            }
            if request.files.count > maxFiles {
                promptLines.append("... and \(request.files.count - maxFiles) more files")
            }
        }
        let trimmedDiff = request.diffExcerpt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedDiff.isEmpty {
            promptLines.append("Diff:")
            if trimmedDiff.count <= maxDiffChars {
                promptLines.append(trimmedDiff)
            } else {
                let prefix = String(trimmedDiff.prefix(maxDiffChars))
                if let lastNewline = prefix.lastIndex(of: "\n") {
                    promptLines.append(String(prefix[..<lastNewline]))
                } else {
                    promptLines.append(prefix)
                }
                promptLines.append("[diff truncated]")
            }
        }
        let prompt = promptLines.joined(separator: "\n")

        do {
            let rootSchema = DynamicGenerationSchema(
                name: "CommitMessage",
                description: "A concise Git commit message describing the provided changes",
                properties: [
                    DynamicGenerationSchema.Property(
                        name: "subject",
                        description: "Concise imperative commit subject line, under 72 characters, no trailing period",
                        schema: DynamicGenerationSchema(type: String.self)
                    ),
                    DynamicGenerationSchema.Property(
                        name: "body",
                        description: "Optional brief body only when changes span multiple distinct areas; empty string for simple changes",
                        schema: DynamicGenerationSchema(type: String.self)
                    )
                ]
            )
            let schema = try GenerationSchema(root: rootSchema, dependencies: [])
            let session = LanguageModelSession(
                model: SystemLanguageModel.default,
                instructions: """
                Write a concise, accurate Git commit message based strictly on the provided file list and diff.
                Use imperative mood for the subject line (for example: "Add commit message generator", "Fix sidebar scroll offset").
                Keep the subject under 72 characters with no trailing period, quotes, or markdown.
                Leave body empty for small or single-purpose changes; only add a short body when multiple distinct changes need summarizing.
                """
            )
            let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 160)
            let response = try await session.respond(to: prompt, schema: schema, options: options)
            guard !Task.isCancelled else { return nil }

            let rawSubject = try response.content.value(String.self, forProperty: "subject")
            let rawBody = (try? response.content.value(String.self, forProperty: "body")) ?? ""
            guard let formatted = CommitMessageValidator.format(subject: rawSubject, body: rawBody) else {
                await cache.storeCommitMessage(nil, for: cacheKey)
                return nil
            }
            let elapsedMs = elapsedMilliseconds(since: start)
            await cache.storeCommitMessage(formatted, for: cacheKey)
            log("generateCommitMessage files=\(request.files.count) ms=\(String(format: "%.1f", elapsedMs))")
            return formatted
        } catch {
            log("generateCommitMessage error=\(error.localizedDescription)")
            return nil
        }
        #else
        return nil
        #endif
    }

    // MARK: - Ask about Pre

    public func answerHelpQuestion(_ request: HelpAnswerRequest) async -> HelpAnswer? {
        guard availability().isAvailable else { return nil }
        let cacheKey = request.cacheKey
        let cached = await cache.helpAnswer(for: cacheKey)
        if cached.hit { return cached.value }

        #if canImport(FoundationModels)
        let start = ContinuousClock.now
        let passage = request.passage
        // The question goes last, after the stable Guide text (see the skill's prompt layout notes).
        let prompt = """
        User Guide: \(passage.topicTitle) › \(passage.heading)
        \(passage.text)

        Question: "\(sanitizeSingleLine(request.question, maxLength: 300))"
        """
        do {
            let rootSchema = DynamicGenerationSchema(
                name: "HelpAnswer",
                description: "An answer to a question about the Pre editor, taken only from the User Guide text",
                properties: [
                    // The answer comes first: deciding `answered` before writing made the model
                    // decline questions the text covers (live check, 2026-12-03).
                    DynamicGenerationSchema.Property(
                        name: "answer",
                        description: "One to three short sentences answering the question from the User Guide text",
                        schema: DynamicGenerationSchema(type: String.self)
                    ),
                    DynamicGenerationSchema.Property(
                        name: "answered",
                        description: "true when the answer comes from the User Guide text; false when the text doesn't cover the question",
                        schema: DynamicGenerationSchema(type: Bool.self)
                    )
                ]
            )
            let schema = try GenerationSchema(root: rootSchema, dependencies: [])
            let session = LanguageModelSession(
                model: SystemLanguageModel.default,
                instructions: """
                You answer questions about Pre, a macOS code editor, using only the User Guide text you are given.
                Answer in one to three short sentences, addressed to the person asking ("Press ⌘L…").
                Name menu items, settings and keyboard shortcuts exactly as the text writes them, in **bold** where the text bolds them.
                Never add steps, shortcuts or features the text doesn't mention.
                If the text doesn't cover the question, set answered to false.
                """
            )
            let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 200)
            let response = try await session.respond(to: prompt, schema: schema, options: options)
            guard !Task.isCancelled else { return nil }
            let answered = (try? response.content.value(Bool.self, forProperty: "answered")) ?? false
            let raw = (try? response.content.value(String.self, forProperty: "answer")) ?? ""
            let answer = HelpAnswer.validated(raw, answered: answered, for: request)
            await cache.storeHelpAnswer(answer, for: cacheKey)
            log("answerHelpQuestion topic=\(passage.topicID) answered=\(answer != nil) ms=\(String(format: "%.1f", elapsedMilliseconds(since: start)))")
            return answer
        } catch {
            log("answerHelpQuestion error=\(error.localizedDescription)")
            return nil
        }
        #else
        return nil
        #endif
    }

    // MARK: - Chat Titles

    /// Not cached: each chat asks once, and greedy decoding gives the same title for the same input.
    public func generateChatTitle(_ request: ChatTitleRequest) async -> String? {
        guard !request.firstMessage.isEmpty, availability().isAvailable else { return nil }

        #if canImport(FoundationModels)
        let start = ContinuousClock.now
        var lines: [String] = []
        if !request.attachmentTitles.isEmpty {
            lines.append("Attached: " + request.attachmentTitles.map { sanitizeSingleLine($0, maxLength: 60) }.joined(separator: ", "))
        }
        if !request.editedFiles.isEmpty {
            lines.append("Files the agent changed: " + request.editedFiles.joined(separator: ", "))
        }
        if !request.replyExcerpt.isEmpty {
            lines.append("Start of the agent's reply:\n\(request.replyExcerpt)")
        }
        lines.append("First message: \"\(request.firstMessage)\"")
        let prompt = lines.joined(separator: "\n\n")
        do {
            let rootSchema = DynamicGenerationSchema(
                name: "ChatTitle",
                description: "A short title for a coding chat",
                properties: [
                    DynamicGenerationSchema.Property(
                        name: "title",
                        description: "Two to five words naming the task, in sentence case, no quotes or trailing period",
                        schema: DynamicGenerationSchema(type: String.self)
                    )
                ]
            )
            let schema = try GenerationSchema(root: rootSchema, dependencies: [])
            let session = LanguageModelSession(
                model: SystemLanguageModel.default,
                instructions: """
                You name chats between a programmer and a coding agent, like a sidebar label.
                Write two to five words that say what the chat is about, for example "Fix sidebar scroll offset" or "Explain chat archive format".
                Name the concrete subject (a file, feature or error) rather than the kind of request. Never answer the message.
                """
            )
            let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 30)
            let response = try await session.respond(to: prompt, schema: schema, options: options)
            guard !Task.isCancelled else { return nil }
            let raw = (try? response.content.value(String.self, forProperty: "title")) ?? ""
            let title = ChatTitleValidator.format(raw)
            log("generateChatTitle title=\(title ?? "nil") ms=\(String(format: "%.1f", elapsedMilliseconds(since: start)))")
            return title
        } catch {
            log("generateChatTitle error=\(error.localizedDescription)")
            return nil
        }
        #else
        return nil
        #endif
    }

    // MARK: - Surface 6: Chat Context Picker Suggestions

    public func suggestChatContext(_ request: ChatContextSuggestionRequest) async -> [ChatContextSuggestion] {
        guard !request.candidates.isEmpty else { return [] }
        let status = availability()
        guard case let .available(_, contextSize) = status else { return [] }

        let cacheKey = request.cacheKey
        if let cached = await cache.chatContext(for: cacheKey) {
            return cached
        }

        #if canImport(FoundationModels)
        let start = ContinuousClock.now
        let maxCandidates = contextSize >= 8192 ? 18 : 10
        let bounded = Array(request.candidates.prefix(maxCandidates))
        let slotToCandidate = Dictionary(uniqueKeysWithValues: bounded.enumerated().map { ("\($0.offset + 1)", $0.element) })
        let slots = bounded.indices.map { "\($0 + 1)" }

        var lines: [String] = ["Available context candidates:"]
        for (idx, candidate) in bounded.enumerated() {
            let detailSuffix = candidate.detail.isEmpty ? "" : " — \(candidate.detail)"
            lines.append("[\(idx + 1)] (\(candidate.kind.rawValue)) \(candidate.title)\(detailSuffix)")
        }
        if !request.draft.isEmpty {
            lines.append("Chat draft: \"\(request.draft)\"")
        } else {
            lines.append("Chat draft: (empty — suggest the most directly useful active context such as problems, selection, or recent find results)")
        }
        let prompt = lines.joined(separator: "\n")

        do {
            let slotSchema = DynamicGenerationSchema(
                name: "ContextSlot",
                description: "Candidate number from the list",
                anyOf: slots
            )
            let itemSchema = DynamicGenerationSchema(
                name: "SuggestedContextItem",
                properties: [
                    DynamicGenerationSchema.Property(name: "slot", description: "Candidate number", schema: slotSchema),
                    DynamicGenerationSchema.Property(name: "reason", description: "Short 3 to 8 word reason grounded in the draft and candidate", schema: DynamicGenerationSchema(type: String.self))
                ]
            )
            let rootSchema = DynamicGenerationSchema(
                name: "ChatContextSuggestions",
                description: "Up to 3 most relevant existing context candidates to attach",
                properties: [
                    DynamicGenerationSchema.Property(
                        name: "suggestions",
                        description: "Top 1 to 3 relevant candidates (empty if none relate)",
                        schema: DynamicGenerationSchema(arrayOf: itemSchema, minimumElements: 0, maximumElements: min(3, slots.count))
                    )
                ]
            )
            let schema = try GenerationSchema(root: rootSchema, dependencies: [])
            let session = LanguageModelSession(
                model: SystemLanguageModel.default,
                instructions: """
                Pick up to 3 existing context candidates that would most help answer the developer's chat draft.
                Only pick candidate numbers from the provided list. Skip unrelated items and return an empty array if nothing clearly matches.
                Keep each reason concise (3 to 8 words) and grounded strictly in the candidate's title, detail, and draft.
                """
            )
            let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 180)
            let response = try await session.respond(to: prompt, schema: schema, options: options)
            guard !Task.isCancelled else { return [] }

            let rawItems = (try? response.content.value([GeneratedContent].self, forProperty: "suggestions")) ?? []
            var pairs: [(candidateID: String, reason: String)] = []
            for item in rawItems {
                if let slot = try? item.value(String.self, forProperty: "slot"),
                   let candidate = slotToCandidate[slot],
                   let reason = try? item.value(String.self, forProperty: "reason") {
                    pairs.append((candidate.id, reason))
                }
            }
            let validated = ChatContextSuggestionValidator.validate(pairs, for: request)
            await cache.storeChatContext(validated, for: cacheKey)
            log("suggestChatContext candidates=\(bounded.count) suggested=\(validated.count) ms=\(String(format: "%.1f", elapsedMilliseconds(since: start)))")
            return validated
        } catch {
            log("suggestChatContext error=\(error.localizedDescription)")
            return []
        }
        #else
        return []
        #endif
    }

    // MARK: - Bounded Context Selection Helpers

    private func selectRelevantCommands(_ commands: [IntentCandidateCommand], for query: String, limit: Int) -> [IntentCandidateCommand] {
        guard commands.count > limit else { return commands }
        let words = query.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        let scored = commands.enumerated().map { idx, cmd -> (score: Int, idx: Int, cmd: IntentCandidateCommand) in
            let haystack = "\(cmd.id) \(cmd.title) \(cmd.category)".lowercased()
            var score = 0
            for w in words where w.count >= 2 {
                if haystack.contains(w) { score += 10 }
            }
            if let fuzzy = CommandRegistry.score(query, in: cmd.title) {
                score += max(1, fuzzy / 4)
            }
            return (score, idx, cmd)
        }
        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.idx < rhs.idx
            }
            .prefix(limit)
            .map(\.cmd)
    }

    private func selectRelevantSettings(_ settings: [IntentCandidateSetting], for query: String, limit: Int) -> [IntentCandidateSetting] {
        guard settings.count > limit else { return settings }
        let words = query.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        let scored = settings.enumerated().map { idx, setting -> (score: Int, idx: Int, setting: IntentCandidateSetting) in
            let haystack = "\(setting.key) \(setting.title) \(setting.description) \(setting.allowedValues.joined(separator: " "))".lowercased()
            var score = 0
            for w in words where w.count >= 2 {
                if haystack.contains(w) { score += 10 }
            }
            return (score, idx, setting)
        }
        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.idx < rhs.idx
            }
            .prefix(limit)
            .map(\.setting)
    }

    private func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: .now)
        return Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1e15
    }

    private func log(_ message: String) {
        debugLog?(message)
    }
}
