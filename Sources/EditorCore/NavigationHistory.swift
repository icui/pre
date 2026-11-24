import Foundation

/// A cursor location in a file, tracked by canonical URL and 1-based line/column so edits
/// elsewhere don't invalidate nearby jumps.
public struct NavigationLocation: Equatable, Hashable, Sendable {
    public var url: URL
    public var line: Int
    public var column: Int

    public init(url: URL, line: Int, column: Int = 1) {
        self.url = url
        self.line = max(1, line)
        self.column = max(1, column)
    }
}

/// Per-window Back/Forward history of cursor positions across files (`⌃⌘←` / `⌃⌘→`).
/// Nearby movements within the same file update the current entry in place instead of
/// cluttering the stack; file switches, distant jumps, and explicit jumps push a new entry.
public struct NavigationHistory: Equatable, Sendable {
    public private(set) var backStack: [NavigationLocation] = []
    public private(set) var current: NavigationLocation?
    public private(set) var forwardStack: [NavigationLocation] = []

    public let lineThreshold: Int
    public let maxEntries: Int

    public init(lineThreshold: Int = 10, maxEntries: Int = 100) {
        self.lineThreshold = max(1, lineThreshold)
        self.maxEntries = max(1, maxEntries)
    }

    public var canGoBack: Bool { !backStack.isEmpty }
    public var canGoForward: Bool { !forwardStack.isEmpty }

    /// Records a cursor position. Nearby moves in the same file coalesce into `current` unless
    /// `forceNew` is true (e.g. an explicit Go to Line jump).
    public mutating func record(_ location: NavigationLocation, forceNew: Bool = false) {
        guard let existing = current else {
            current = location
            return
        }
        if existing == location { return }
        if !forceNew && existing.url == location.url && abs(existing.line - location.line) < lineThreshold {
            current = location
            return
        }
        if backStack.last != existing {
            backStack.append(existing)
            if backStack.count > maxEntries {
                backStack.removeFirst(backStack.count - maxEntries)
            }
        }
        current = location
        forwardStack.removeAll()
    }

    /// Steps backward to the most recent valid entry (skipping deleted/unusable entries).
    public mutating func goBack(isValid: (NavigationLocation) -> Bool = { _ in true }) -> NavigationLocation? {
        guard let existing = current else { return nil }
        while let target = backStack.popLast() {
            guard isValid(target) else { continue }
            if target == existing { continue }
            forwardStack.append(existing)
            current = target
            return target
        }
        return nil
    }

    /// Steps forward to the next valid entry (skipping deleted/unusable entries).
    public mutating func goForward(isValid: (NavigationLocation) -> Bool = { _ in true }) -> NavigationLocation? {
        guard let existing = current else { return nil }
        while let target = forwardStack.popLast() {
            guard isValid(target) else { continue }
            if target == existing { continue }
            backStack.append(existing)
            current = target
            return target
        }
        return nil
    }

    /// Updates stored URLs when a file is renamed on disk.
    public mutating func rename(from oldURL: URL, to newURL: URL) {
        func map(_ loc: NavigationLocation) -> NavigationLocation {
            loc.url == oldURL ? NavigationLocation(url: newURL, line: loc.line, column: loc.column) : loc
        }
        backStack = backStack.map(map)
        current = current.map(map)
        forwardStack = forwardStack.map(map)
    }
}
