import Foundation

/// A buffer's saved text and whether the current text differs from it. Comparing content
/// rather than counting edits means undoing back to the saved text clears the edited state,
/// as it does in document-based Mac apps.
public struct SavedState: Equatable, Sendable {
    public private(set) var savedText: String

    public init(savedText: String) { self.savedText = savedText }

    public func isDirty(_ current: String) -> Bool { current != savedText }

    public mutating func markSaved(_ text: String) { savedText = text }
}

/// Reading and writing a buffer's file. UTF-8 only until disk sync (step 3) preserves
/// encodings and line endings.
public enum TextFile {
    public enum ReadError: Error, Equatable { case notUTF8 }

    public static func read(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) else { throw ReadError.notUTF8 }
        return text
    }

    /// Atomic, so a failed write leaves the old file in place.
    public static func write(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url, options: .atomic)
    }
}

/// Which unsaved files a close would affect, and how to ask about them.
public enum UnsavedChanges {
    /// Closing a view asks when it shows an unsaved file (an entry has at most one view).
    public static func needsDecision(closing view: MainAreaLayout.ViewID, in layout: MainAreaLayout,
                                     unsaved: Set<SmartEntry.ID>) -> SmartEntry.ID? {
        guard let entry = layout.entry(in: view), unsaved.contains(entry) else { return nil }
        return entry
    }

    public enum Scope: Equatable, Sendable { case view, window, app }

    public struct Prompt: Equatable, Sendable {
        public var message: String
        public var information: String
        public var saveTitle: String
        public var discardTitle: String
    }

    /// The alert text for closing `scope` with these unsaved file names, nil when none.
    public static func prompt(for names: [String], scope: Scope) -> Prompt? {
        guard let first = names.first else { return nil }
        let information = "Your changes will be lost if you don't save them."
        if names.count == 1 {
            return Prompt(message: "Do you want to save the changes you made to \(first)?",
                          information: information, saveTitle: "Save", discardTitle: "Don't Save")
        }
        let action = switch scope {
        case .view, .window: "closing this window"
        case .app: "quitting"
        }
        let list = names.count <= 5 ? names.joined(separator: ", ") : names.prefix(5).joined(separator: ", ") + ", …"
        return Prompt(message: "Do you want to save the changes to \(names.count) files before \(action)?",
                      information: "\(list)\n\n\(information)", saveTitle: "Save All", discardTitle: "Don't Save")
    }
}
