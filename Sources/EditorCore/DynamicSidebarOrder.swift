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
    case folders = "Folders", home = "Home", find = "Find", settings = "Settings"
    case changes = "Changes", terminals = "Terminals", history = "Terminal History"
    case builds = "Builds", problems = "Problems", files = "Files", commits = "Commits"
    case chats = "Chats", closed = "Recently Closed"

    init(_ entry: SmartEntry) {
        switch entry.kind {
        case .mainFolder, .referenceFolder, .folder: self = .folders
        case .home: self = .home
        case .settings: self = .settings
        case .find: self = .find
        case .changes, .diff: self = .changes
        case .terminal: self = entry.id.hasPrefix("terminal-history:") ? .history : .terminals
        case .tasksEditor, .build: self = .builds
        case .problems: self = .problems
        case .file: self = .files
        case .commit: self = .commits
        case .chat: self = .chats
        case .recentlyClosed: self = .closed
        }
    }

    public static func normalized(_ names: [String]) -> [Self] {
        var seen = Set<Self>()
        return (names.compactMap(Self.init(rawValue:)) + allCases).filter { seen.insert($0).inserted }
    }
}

public struct DynamicSidebarOrder: Sendable {
    private var clock = 0
    private var activity: [String: Int] = [:]

    public init() {}

    public mutating func record(_ id: String) {
        clock += 1
        activity[id] = clock
    }

    /// Gives `new` the activity of `old` (or makes it the latest when `old` has none),
    /// so an archive of a closed terminal ranks where the terminal did.
    public mutating func transfer(from old: String, to new: String) {
        if let time = activity.removeValue(forKey: old) { activity[new] = time } else { record(new) }
    }

    public func sorted(_ entries: [SmartEntry], mode: DynamicSidebarMode, custom: [String],
                       heldOrder: [String]? = nil, limits: [DynamicSidebarGroup: Int] = [:]) -> [SmartEntry] {
        // Choose the most recently used members even when group positions are fixed.
        // A held sidebar keeps its current members first until interaction ends.
        func limited(_ candidates: [SmartEntry]) -> [SmartEntry] {
            var remaining = limits
            return candidates.filter { entry in
                let key = DynamicSidebarGroup(entry)
                guard let count = remaining[key], count >= 0 else { return true }
                guard count > 0 else { return false }
                remaining[key] = count - 1
                return true
            }
        }
        if let heldOrder {
            let positions = Dictionary(uniqueKeysWithValues: heldOrder.enumerated().map { ($1, $0) })
            return limited(entries.sorted { positions[$0.id, default: .max] < positions[$1.id, default: .max] })
        }
        let groups = DynamicSidebarGroup.normalized(custom)
        func group(_ entry: SmartEntry) -> DynamicSidebarGroup {
            let group = DynamicSidebarGroup(entry)
            return mode == .groups && group == .problems ? .builds : group
        }
        func time(_ entry: SmartEntry) -> Int {
            activity[entry.id] ?? (group(entry) == .history ? -1 : 0)
        }
        let visible: [SmartEntry]
        if limits.values.contains(where: { $0 >= 0 }) {
            let candidates = limited(entries.sorted { time($0) > time($1) })
            let ids = Set(candidates.map(\.id))
            visible = entries.filter { ids.contains($0.id) }
        } else {
            visible = entries
        }
        var latest: [DynamicSidebarGroup: Int] = [:]
        for entry in visible {
            let key = group(entry)
            latest[key] = max(latest[key] ?? .min, time(entry))
        }
        return visible.sorted { lhs, rhs in
            let a = group(lhs), b = group(rhs)
            switch mode {
            case .entries: return time(lhs) > time(rhs)
            case .custom: return groups.firstIndex(of: a)! < groups.firstIndex(of: b)!
            case .groups:
                if a == b { return time(lhs) > time(rhs) }
                if latest[a] != latest[b] { return latest[a]! > latest[b]! }
                return DynamicSidebarGroup.allCases.firstIndex(of: a)! < DynamicSidebarGroup.allCases.firstIndex(of: b)!
            }
        }
    }
}
