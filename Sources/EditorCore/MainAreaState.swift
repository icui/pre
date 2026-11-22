import Foundation

/// Where a dragged entry lands on a view: the middle replaces it, an edge band splits that side.
public enum DropZone: Equatable, Sendable {
    case replace
    case split(MainAreaLayout.Edge)

    /// Share of the width (or height) each edge band takes.
    public static let edgeBand = 0.25

    /// The zone under `point`, given in the view's own coordinates (any origin convention for
    /// the vertical axis is fine as long as `top` is `y == 0`). Inside an edge band the nearest
    /// edge wins; at a corner the edge nearer in proportion to the view's size wins, and a tie
    /// goes to left/right.
    public static func zone(at point: CGPoint, in size: CGSize, band: Double = edgeBand) -> DropZone {
        guard size.width > 0, size.height > 0 else { return .replace }
        let fx = min(max(point.x / size.width, 0), 1)
        let fy = min(max(point.y / size.height, 0), 1)
        let dx = min(fx, 1 - fx)
        let dy = min(fy, 1 - fy)
        if min(dx, dy) >= band { return .replace }
        if dx <= dy { return .split(fx < 0.5 ? .left : .right) }
        return .split(fy < 0.5 ? .top : .bottom)
    }

    /// The zone for dragging `entry` over `view`. Its own view is one zone: a drop there only
    /// focuses it, so offering edges would promise a split that never happens.
    public static func zone(dragging entry: String?, over view: MainAreaLayout.ViewID,
                            in layout: MainAreaLayout, at point: CGPoint, size: CGSize) -> DropZone {
        if let entry, layout.entry(in: view) == entry { return .replace }
        return zone(at: point, in: size)
    }

    public func location(in view: MainAreaLayout.ViewID) -> MainAreaLayout.Location {
        switch self {
        case .replace: .replace(view)
        case let .split(edge): .split(view, edge)
        }
    }
}

/// Where each entry was last shown, so clicking it in the sidebar brings it back there.
public struct LocationMemory: Equatable, Sendable, Codable {
    /// What to fall back on when the remembered view is gone.
    public enum Fallback: Equatable, Sendable, Codable {
        /// It was split off `entry` on this edge.
        case split(entry: String, edge: MainAreaLayout.Edge)
        /// It took over the view that held `entry`.
        case replaced(entry: String)
    }

    public struct Record: Equatable, Sendable, Codable {
        public var view: MainAreaLayout.ViewID
        public var fallback: Fallback?
    }

    public private(set) var records: [String: Record] = [:]

    public init() {}

    public func record(for entry: String) -> Record? { records[entry] }

    public mutating func remember(_ entry: String, view: MainAreaLayout.ViewID, fallback: Fallback?) {
        records[entry] = Record(view: view, fallback: fallback)
    }

    public mutating func forget(_ entry: String) { records[entry] = nil }

    /// Remembered view if it still exists (the entry replaces whatever shows there), else the
    /// fallback: split the anchor entry's view on the same edge, or replace the entry it replaced
    /// if it is still open. `nil` means nothing usable is remembered.
    public func location(for entry: String, in layout: MainAreaLayout) -> MainAreaLayout.Location? {
        guard let record = records[entry] else { return nil }
        if layout.entry(in: record.view) != nil { return .replace(record.view) }
        switch record.fallback {
        case let .split(anchor, edge)?:
            if let view = layout.view(containing: anchor) { return .split(view, edge) }
        case let .replaced(old)?:
            if let view = layout.view(containing: old) { return .replace(view) }
        case nil: break
        }
        return nil
    }
}

/// The layout plus its location memory: the whole persisted state of a window's main area.
public struct MainAreaState: Equatable, Sendable, Codable {
    public private(set) var layout = MainAreaLayout()
    public private(set) var memory = LocationMemory()

    public init() {}

    public var focusedEntry: String? { layout.focusedEntry }

    public mutating func focus(_ view: MainAreaLayout.ViewID) { layout.focus(view) }

    /// Opens an entry from the sidebar: an entry already in a view is focused; otherwise it goes
    /// where it was last shown, else at its kind's default location.
    @discardableResult
    public mutating func open(_ entry: SmartEntry) -> MainAreaLayout.ViewID {
        if let existing = layout.view(containing: entry.id) {
            layout.focus(existing)
            return existing
        }
        let location = memory.location(for: entry.id, in: layout)
            ?? DefaultLocation.location(for: entry.kind, in: layout)
        return place(entry.id, at: location)
    }

    /// Opens an entry at an explicit location (a drop or a menu command). An entry already in
    /// another view moves there; dropped on its own view it is only focused.
    @discardableResult
    public mutating func open(_ entry: SmartEntry, at location: MainAreaLayout.Location) -> MainAreaLayout.ViewID {
        if let existing = layout.view(containing: entry.id) {
            if existing == location.view || layout.entry(in: location.view) == nil {
                layout.focus(existing)
                return existing
            }
            layout.close(existing)
        }
        return place(entry.id, at: location)
    }

    private mutating func place(_ entry: String, at location: MainAreaLayout.Location?) -> MainAreaLayout.ViewID {
        var fallback: LocationMemory.Fallback?
        switch location {
        case let .replace(view)?:
            fallback = layout.entry(in: view).map { .replaced(entry: $0) }
        case let .split(view, edge)?:
            fallback = layout.entry(in: view).map { .split(entry: $0, edge: edge) }
        case nil: break
        }
        let view = layout.open(entry, at: location)
        memory.remember(entry, view: view, fallback: fallback)
        return view
    }

    /// Closes a view. Its entry keeps its memory, so it reopens at the fallback.
    public mutating func close(_ view: MainAreaLayout.ViewID) { layout.close(view) }

    /// Drops every entry for which `isValid` is false from the layout (collapsing its split)
    /// and from the memory, and forgets fallbacks that name them.
    public mutating func prune(keeping isValid: (String) -> Bool) {
        for leaf in layout.leaves where !isValid(leaf.entry) { layout.close(leaf.view) }
        for (entry, record) in memory.records {
            if !isValid(entry) { memory.forget(entry); continue }
            switch record.fallback {
            case let .split(anchor, _)? where !isValid(anchor), let .replaced(anchor)? where !isValid(anchor):
                memory.remember(entry, view: record.view, fallback: nil)
            default: break
            }
        }
    }
}

/// The main folder's `.pre/main-area.json`: the layout (with view IDs), the location memory
/// and the recently opened files, so a window returns as it was. Paths are absolute.
public enum MainAreaStore {
    public static func fileURL(main: URL) -> URL {
        PreFolder.url(main: main).appending(path: "main-area.json", directoryHint: .notDirectory)
    }

    public static let currentVersion = 1

    public struct File: Equatable, Codable, Sendable {
        public var version = MainAreaStore.currentVersion
        public var state: MainAreaState
        /// Absolute paths of recently opened files, newest first.
        public var recentFiles: [String]

        public init(state: MainAreaState, recentFiles: [String]) {
            self.state = state
            self.recentFiles = recentFiles
        }
    }

    /// Entry IDs that name a file or folder are valid while it exists; other IDs always are.
    public static func exists(_ id: String, fileManager: FileManager = .default) -> Bool {
        for prefix in ["file:", "folder:"] where id.hasPrefix(prefix) {
            return fileManager.fileExists(atPath: String(id.dropFirst(prefix.count)))
        }
        return true
    }

    /// Entries whose file or folder no longer exists are dropped. `nil` when there is no file,
    /// or it is unreadable or from a newer version.
    public static func load(main: URL, fileManager: FileManager = .default) -> File? {
        guard let data = try? Data(contentsOf: fileURL(main: main)),
              var file = try? JSONDecoder().decode(File.self, from: data),
              file.version <= currentVersion else { return nil }
        file.state.prune { exists($0, fileManager: fileManager) }
        file.recentFiles.removeAll { !fileManager.fileExists(atPath: $0) }
        return file
    }

    /// Writes nothing, and creates no `.pre/`, for an empty state that was never saved.
    public static func save(_ file: File, main: URL, keepOutOfGit: Bool = true) throws {
        let url = fileURL(main: main)
        if file.state.layout.isEmpty, file.recentFiles.isEmpty, !FileManager.default.fileExists(atPath: url.path) { return }
        try PreFolder.prepare(main: main, keepOutOfGit: keepOutOfGit)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(file).write(to: url, options: .atomic)
    }
}
