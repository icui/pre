import Foundation

/// What an open buffer should do when its file changes on disk. The rule: never lose either
/// version. A clean buffer follows the disk; a buffer with unsaved edits asks.
public enum DiskSync {
    /// The file as it is on disk now.
    public enum DiskRead: Equatable, Sendable {
        case missing
        /// Not text Pre can read (it became binary, or another encoding).
        case unreadable(DiskDigest)
        case text(DiskText)
    }

    public enum Outcome: Equatable, Sendable {
        /// The disk still has the revision the buffer knows (often the buffer's own save).
        case unchanged
        /// The disk now has exactly the buffer's text: take it as saved.
        case adopt(DiskText)
        /// No unsaved edits: show the disk version.
        case reload(DiskText)
        /// Unsaved edits and a different disk version: the person chooses.
        case conflict(DiskText)
        case deleted
        case unreadable
    }

    public static func read(_ url: URL) -> DiskRead {
        guard let data = try? Data(contentsOf: url) else { return .missing }
        guard let text = try? TextFile.decode(data) else { return .unreadable(DiskDigest(data)) }
        return .text(text)
    }

    /// `hasUnsavedEdits` compares the text with the last saved or loaded text only (not the
    /// missing-file state), since that is what would be lost by a reload.
    public static func reconcile(known: DiskDigest?, text: String, hasUnsavedEdits: Bool, disk: DiskRead) -> Outcome {
        switch disk {
        case .missing:
            return .deleted
        case let .unreadable(digest):
            return digest == known ? .unchanged : .unreadable
        case let .text(disk):
            if disk.digest == known { return .unchanged }
            if disk.text == text { return .adopt(disk) }
            return hasUnsavedEdits ? .conflict(disk) : .reload(disk)
        }
    }

    /// The smallest single replacement (in UTF-16 offsets, as `NSString`/`NSTextStorage` use)
    /// turning `old` into `new`: the common prefix and suffix stay, so selection and scroll
    /// position outside the change survive a reload.
    public static func change(from old: String, to new: String) -> (range: NSRange, replacement: String)? {
        let a = Array(old.utf16), b = Array(new.utf16)
        if a == b { return nil }
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix,
              a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
        // Don't split a surrogate pair at either boundary.
        func isLowSurrogate(_ unit: UInt16) -> Bool { (0xDC00...0xDFFF).contains(unit) }
        while prefix > 0, (prefix < a.count && isLowSurrogate(a[prefix])) || (prefix < b.count && isLowSurrogate(b[prefix])) {
            prefix -= 1
        }
        while suffix > 0, isLowSurrogate(a[a.count - suffix]) || isLowSurrogate(b[b.count - suffix]) {
            suffix -= 1
        }
        let replacement = String(decoding: b[prefix..<(b.count - suffix)], as: UTF16.self)
        return (NSRange(location: prefix, length: a.count - suffix - prefix), replacement)
    }

    /// Where a disk version that is about to be overwritten is kept:
    /// `Recovered/<name> (disk version 2026-11-22 at 14-03-05).<ext>`, never replacing a copy.
    public static func recoveryURL(for file: URL, in folder: URL, date: Date,
                                   exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH-mm-ss"
        let ext = file.pathExtension
        let base = file.deletingPathExtension().lastPathComponent + " (disk version \(formatter.string(from: date))"
        var attempt = 1
        while true {
            let name = base + (attempt == 1 ? ")" : " \(attempt))") + (ext.isEmpty ? "" : "." + ext)
            let url = folder.appending(path: name)
            if !exists(url) { return url }
            attempt += 1
        }
    }

    /// `~/Library/Application Support/Pre/Recovered`.
    public static var recoveryFolder: URL {
        URL.applicationSupportDirectory.appending(path: "Pre/Recovered", directoryHint: .isDirectory)
    }
}
