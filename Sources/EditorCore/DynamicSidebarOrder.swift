public enum DynamicSidebarMode: String, CaseIterable, Sendable {
    case groups, entries, custom

    public var title: String {
        switch self {
        case .groups: "Groups by Recent Activity"
        case .entries: "Entries by Recent Activity"
        case .custom: "Custom Group Order"
        }
    }
}

public enum DynamicSidebarGroup: String, CaseIterable, Sendable {
    case folders = "Folders", home = "Home", find = "Find", settings = "Settings", help = "Help"
    case changes = "Changes", terminals = "Terminals", history = "Terminal History"
    case builds = "Builds", problems = "Problems", files = "Files", commits = "Commits"
    case chats = "Chats", closed = "Recently Closed", historyPane = "History"

    public init(_ entry: SmartEntry) {
        switch entry.kind {
        case .mainFolder, .referenceFolder, .folder: self = .folders
        case .home: self = .home
        case .help: self = .help
        case .settings: self = .settings
        case .find: self = .find
        case .changes, .diff, .worktrees: self = .changes
        case .terminal: self = entry.id.hasPrefix("terminal-history:") ? .history : .terminals
        case .tasksEditor, .build: self = .builds
        case .problems: self = .problems
        case .file: self = .files
        case .commit: self = .commits
        case .chat, .plan: self = .chats
        case .recentlyClosed: self = .closed
        case .history: self = .historyPane
        }
    }

    public static func normalized(_ names: [String]) -> [Self] {
        var seen = Set<Self>()
        return (names.compactMap(Self.init(rawValue:)) + allCases).filter { seen.insert($0).inserted }
    }
}

public struct DynamicSidebarOrder: Sendable {
    private var justDropped: String?
    private var clock = 0
    private var activity: [String: Int] = [:]

    public init() {}

    public mutating func record(_ id: String) {
        justDropped = nil
        clock += 1
        activity[id] = clock
    }

    public mutating func recordDrop(_ id: String) {
        record(id)
        justDropped = id
    }

    /// Monotonic interaction counter for `id` (0 if never recorded).
    public func rank(for id: String) -> Int {
        activity[id] ?? 0
    }

    /// Gives `new` the activity of `old` (or makes it the latest when `old` has none),
    /// so an archive of a closed terminal ranks where the terminal did.
    public mutating func transfer(from old: String, to new: String) {
        if let time = activity.removeValue(forKey: old) { activity[new] = time } else { record(new) }
    }

    /// Past terminals (`.history`) must arrive newest-closed first, commits newest first and
    /// past chats newest-finished first; limits keep the first rows of each. Past terminals are
    /// ordered by closing time; their activity only places the group (or the rows in `.entries` mode).
    ///
    /// Entries in `openIDs` (currently open in a main-area pane or popup) are excluded from
    /// `limits` and never dropped while `heldOrder` is active: limits cap only non-open entries,
    /// and while held, an unheld open entry is placed immediately in its group (or at the top in
    /// `.entries` mode) without reshuffling held rows.
    ///
    /// When `preferredOrder` (from `CuratedSidebarRanker` + optional AFM3 smart boost) is supplied
    /// and `heldOrder` is nil, it refines entry ordering while preserving `limits`, `.custom` group
    /// positions, and past-terminal closing order. Entries it doesn't list appeared since it was
    /// computed, so they show without waiting for a new one: an entry the user opened or created
    /// (it has activity) ranks ahead of the listed ones, by recency; one that just arrived (a new
    /// commit) takes its group's best place. Commits keep newest-first order within their group.
    ///
    /// `unlimitedIDs` (unsaved files, suggested extra entries) are shown like open entries without
    /// counting toward `limits`; `priorityIDs` (build errors, unreviewed agent changes) fill a
    /// group's limited rows before other entries but still count toward the limit.
    public func sorted(_ entries: [SmartEntry], mode: DynamicSidebarMode, custom: [String],
                       heldOrder: [String]? = nil, limits: [DynamicSidebarGroup: Int] = [:],
                       preferredOrder: [String]? = nil,
                       openIDs: Set<String> = [], unlimitedIDs: Set<String> = [],
                       priorityIDs: Set<String> = []) -> [SmartEntry] {
        var limits = limits
        var entries = entries
        let exempt = openIDs.union(unlimitedIDs)
        // Past terminals, commits and past chats arrive newest first; their limits cap only
        // non-exempt rows, so any currently open pane or popup stays visible in addition.
        for fixed in [DynamicSidebarGroup.history, .commits, .chats] {
            guard let count = limits.removeValue(forKey: fixed), count >= 0 else { continue }
            let groupEntries = entries.filter { DynamicSidebarGroup($0) == fixed }
            let exemptInGroup = Set(groupEntries.filter { exempt.contains($0.id) }.map(\.id))
            let rest = groupEntries.filter { !exemptInGroup.contains($0.id) }
            let closedKept = (rest.filter { priorityIDs.contains($0.id) } + rest.filter { !priorityIDs.contains($0.id) })
                .prefix(count).map(\.id)
            let kept = exemptInGroup.union(closedKept)
            entries.removeAll { DynamicSidebarGroup($0) == fixed && !kept.contains($0.id) }
        }
        // Choose members up to each group limit, priority entries first and then in `candidates`
        // order; exempt entries are always shown and do not count toward the limit.
        func limited(_ candidates: [SmartEntry]) -> [SmartEntry] {
            var remaining = limits
            var kept = Set<String>()
            let rest = candidates.filter { !exempt.contains($0.id) }
            for entry in rest.filter({ priorityIDs.contains($0.id) }) + rest.filter({ !priorityIDs.contains($0.id) }) {
                let key = DynamicSidebarGroup(entry)
                guard let count = remaining[key], count >= 0 else { kept.insert(entry.id); continue }
                guard count > 0 else { continue }
                remaining[key] = count - 1
                kept.insert(entry.id)
            }
            return candidates.filter { exempt.contains($0.id) || kept.contains($0.id) }
        }
        let groups = DynamicSidebarGroup.normalized(custom)
        func group(_ entry: SmartEntry) -> DynamicSidebarGroup {
            let group = DynamicSidebarGroup(entry)
            return mode == .groups && group == .problems ? .builds : group
        }
        if let heldOrder {
            let heldPositions = Dictionary(heldOrder.enumerated().map { ($1, Double($0)) }, uniquingKeysWith: { first, _ in first })
            var groupFirst: [DynamicSidebarGroup: Double] = [:]
            for entry in entries {
                guard let pos = heldPositions[entry.id] else { continue }
                let key = group(entry)
                groupFirst[key] = min(groupFirst[key] ?? .infinity, pos)
            }
            func heldKey(_ entry: SmartEntry) -> Double {
                if let pos = heldPositions[entry.id] { return pos }
                guard openIDs.contains(entry.id) else { return .infinity }
                let key = group(entry)
                if mode != .entries, let first = groupFirst[key] {
                    return first - 0.5
                }
                if mode == .custom, let targetIndex = groups.firstIndex(of: key) {
                    var nextPos: Double?
                    for (heldGroup, first) in groupFirst {
                        if let heldIndex = groups.firstIndex(of: heldGroup), heldIndex > targetIndex {
                            nextPos = min(nextPos ?? .infinity, first)
                        }
                    }
                    return (nextPos ?? Double(heldOrder.count)) - 0.5
                }
                return -1.0
            }
            let ordered = entries.sorted { lhs, rhs in
                let lp = heldKey(lhs), rp = heldKey(rhs)
                if lp != rp { return lp < rp }
                if openIDs.contains(lhs.id) && openIDs.contains(rhs.id) {
                    let la = activity[lhs.id] ?? 0, ra = activity[rhs.id] ?? 0
                    if la != ra { return la > ra }
                }
                return false
            }
            return limited(ordered)
        }
        // A past terminal ranks at least as recent as any terminal closed before it,
        // ties going to the newer one, so rows keep closing order.
        var historyTime: [String: Int] = [:], historyRank: [String: Int] = [:]
        let history = entries.filter { DynamicSidebarGroup($0) == .history }
        var newest = -1
        for (rank, entry) in history.enumerated().reversed() {
            newest = max(newest, activity[entry.id] ?? -1)
            historyTime[entry.id] = newest
            historyRank[entry.id] = rank
        }
        let commitRank = Dictionary(uniqueKeysWithValues:
            entries.filter { DynamicSidebarGroup($0) == .commits }.enumerated().map { ($1.id, $0) })
        let preferredPositions: [String: Double]? = preferredOrder.map { order in
            let listed = Dictionary(order.enumerated().map { ($1, Double($0)) }, uniquingKeysWith: { first, _ in first })
            var groupBest: [DynamicSidebarGroup: Double] = [:]
            for entry in entries {
                guard let pos = listed[entry.id] else { continue }
                groupBest[DynamicSidebarGroup(entry), default: .infinity] = min(groupBest[DynamicSidebarGroup(entry), default: .infinity], pos)
            }
            var positions = listed
            for entry in entries where listed[entry.id] == nil {
                positions[entry.id] = activity[entry.id] != nil
                    ? -1 : groupBest[DynamicSidebarGroup(entry), default: .infinity] - 0.5
            }
            return positions
        }
        func time(_ entry: SmartEntry) -> Int {
            historyTime[entry.id] ?? activity[entry.id] ?? 0
        }
        func newer(_ lhs: SmartEntry, _ rhs: SmartEntry) -> Bool {
            if lhs.id == justDropped || rhs.id == justDropped { return lhs.id != rhs.id && lhs.id == justDropped }
            if let l = historyRank[lhs.id], let r = historyRank[rhs.id], l != r { return l < r }
            if let l = commitRank[lhs.id], let r = commitRank[rhs.id], l != r { return l < r }
            if let positions = preferredPositions {
                let lp = positions[lhs.id, default: .infinity]
                let rp = positions[rhs.id, default: .infinity]
                if lp != rp { return lp < rp }
            }
            let a = time(lhs), b = time(rhs)
            if a != b { return a > b }
            if let l = historyRank[lhs.id], let r = historyRank[rhs.id] { return l < r }
            return false
        }
        let visible: [SmartEntry]
        if limits.values.contains(where: { $0 >= 0 }) {
            let candidates = limited(entries.sorted(by: newer))
            let ids = Set(candidates.map(\.id))
            visible = entries.filter { ids.contains($0.id) }
        } else {
            visible = entries
        }
        var latest: [DynamicSidebarGroup: Int] = [:]
        var bestPreferred: [DynamicSidebarGroup: Double] = [:]
        for entry in visible {
            let key = group(entry)
            latest[key] = max(latest[key] ?? .min, time(entry))
            if let positions = preferredPositions {
                bestPreferred[key] = min(bestPreferred[key] ?? .infinity, positions[entry.id, default: .infinity])
            }
        }
        return visible.sorted { lhs, rhs in
            if lhs.id == justDropped || rhs.id == justDropped { return lhs.id != rhs.id && lhs.id == justDropped }
            let a = group(lhs), b = group(rhs)
            switch mode {
            case .entries: return newer(lhs, rhs)
            case .custom:
                if a == b {
                    if let l = historyRank[lhs.id], let r = historyRank[rhs.id], l != r { return l < r }
                    if let l = commitRank[lhs.id], let r = commitRank[rhs.id], l != r { return l < r }
                    if let positions = preferredPositions {
                        let lp = positions[lhs.id, default: .infinity]
                        let rp = positions[rhs.id, default: .infinity]
                        if lp != rp { return lp < rp }
                    }
                    return (historyRank[lhs.id] ?? 0) < (historyRank[rhs.id] ?? 0)
                }
                return groups.firstIndex(of: a)! < groups.firstIndex(of: b)!
            case .groups:
                if a == b { return newer(lhs, rhs) }
                if preferredPositions != nil {
                    let la = bestPreferred[a, default: .infinity]
                    let lb = bestPreferred[b, default: .infinity]
                    if la != lb { return la < lb }
                }
                if latest[a] != latest[b] { return latest[a]! > latest[b]! }
                return DynamicSidebarGroup.allCases.firstIndex(of: a)! < DynamicSidebarGroup.allCases.firstIndex(of: b)!
            }
        }
    }
}
