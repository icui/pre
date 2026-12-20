import CoreServices
import Foundation

/// One file-system event as FSEvents reports it, with the path already mapped into the
/// watched folder's own spelling (see `FolderWatcher`).
public struct DiskEvent: Equatable, Sendable {
    public var url: URL
    public var fileID: UInt64?
    public var isRenamed: Bool
    /// FSEvents dropped or coalesced events below this path: rescan everything under it.
    public var mustRescan: Bool

    public init(url: URL, fileID: UInt64? = nil, isRenamed: Bool = false, mustRescan: Bool = false) {
        self.url = FileNode.canonical(url)
        self.fileID = fileID
        self.isRenamed = isRenamed
        self.mustRescan = mustRescan
    }
}

/// What a batch of events means for the window: which paths changed (for open buffers),
/// which folders to list again (for the explorer), and which items moved (so entries, views
/// and buffers follow a rename instead of turning into a delete plus a create).
public struct DiskChanges: Equatable, Sendable {
    public struct Rename: Equatable, Sendable {
        public var from: URL
        public var to: URL
    }

    public var changed: Set<URL> = []
    public var folders: Set<URL> = []
    public var renames: [Rename] = []
    /// Folders to relist with everything below them.
    public var rescans: Set<URL> = []

    public init() {}

    public var isEmpty: Bool { changed.isEmpty && rescans.isEmpty }

    /// A rename shows up as two renamed events for the same file ID: the old path (now
    /// missing) and the new one (now present). A renamed event without a partner is a move
    /// into or out of the watched folders, so it counts as a create or delete.
    public init(_ events: [DiskEvent], exists: (URL) -> Bool) {
        var pending: [UInt64: URL] = [:]
        for event in events {
            changed.insert(event.url)
            folders.insert(FileNode.canonical(event.url.deletingLastPathComponent()))
            if event.mustRescan { rescans.insert(event.url) }
            guard event.isRenamed, let id = event.fileID else { continue }
            if let other = pending.removeValue(forKey: id), other != event.url {
                switch (exists(other), exists(event.url)) {
                case (false, true): renames.append(Rename(from: other, to: event.url))
                case (true, false): renames.append(Rename(from: event.url, to: other))
                default: break
                }
            } else {
                pending[id] = event.url
            }
        }
    }

    /// `url` itself, or anything under it if it is a folder.
    public static func url(_ url: URL, isAtOrUnder folder: URL) -> Bool {
        url == folder || url.path.hasPrefix(folder.path + "/")
    }

    /// Where `url` is now, following the renames in order (a renamed folder moves its contents).
    public func destination(of url: URL) -> URL? {
        var current = FileNode.canonical(url)
        var moved = false
        for rename in renames where Self.url(current, isAtOrUnder: rename.from) {
            let suffix = current.path.dropFirst(rename.from.path.count)
            current = FileNode.canonical(URL(filePath: rename.to.path + suffix))
            moved = true
        }
        return moved ? current : nil
    }
}

#if os(macOS)
/// Watches folders recursively with FSEvents (file-level events, about 100 ms latency) and
/// reports each batch on the main queue. Paths are reported under the folder as it was given,
/// even when FSEvents reports the resolved path (`/tmp` is `/private/tmp`).
public final class FolderWatcher: @unchecked Sendable {
    private struct StreamBox: @unchecked Sendable { let ref: FSEventStreamRef }
    private let stateLock = NSLock()
    private var stream: FSEventStreamRef?
    private var stopped = false
    private let roots: [(given: URL, resolved: String)]
    private let handler: @MainActor ([DiskEvent]) -> Void
    private let queue = DispatchQueue(label: "dev.ccui.pre.folder-watcher")

    public init?(folders: [URL], latency: TimeInterval = 0.1, handler: @escaping @MainActor ([DiskEvent]) -> Void) {
        guard !folders.isEmpty else { return nil }
        roots = folders.map { (FileNode.canonical($0), Self.realPath($0)) }
        self.handler = handler
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
            | kFSEventStreamCreateFlagUseExtendedData | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(nil, { _, info, count, paths, flags, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let items = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [[String: Any]] ?? []
            watcher.deliver(items, flags: Array(UnsafeBufferPointer(start: flags, count: count)))
        }, &context, roots.map(\.resolved) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                              latency, flags) else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
            return nil
        }
    }

    deinit { stop() }

    public func stop() {
        stateLock.lock()
        stopped = true
        let active = stream
        stream = nil
        stateLock.unlock()
        guard let active else { return }
        let box = StreamBox(ref: active)
        queue.async {
            FSEventStreamStop(box.ref)
            FSEventStreamInvalidate(box.ref)
            FSEventStreamRelease(box.ref)
        }
    }

    private var isStopped: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return stopped
    }

    private func deliver(_ items: [[String: Any]], flags: [FSEventStreamEventFlags]) {
        guard !isStopped else { return }
        var events: [DiskEvent] = []
        // A dropped batch may report a common ancestor outside the watched roots.
        let gaps = UInt32(kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
                          | kFSEventStreamEventFlagEventIdsWrapped)
        if flags.contains(where: { $0 & gaps != 0 }) {
            events = roots.map { DiskEvent(url: $0.given, mustRescan: true) }
        }
        for (item, flag) in zip(items, flags) {
            guard let path = item[kFSEventStreamEventExtendedDataPathKey as String] as? String,
                  let url = map(path) else { continue }
            let fileID = (item[kFSEventStreamEventExtendedFileIDKey as String] as? NSNumber)?.uint64Value
            let rescan = flag & UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged) != 0
            events.append(DiskEvent(url: url, fileID: fileID,
                                    isRenamed: flag & UInt32(kFSEventStreamEventFlagItemRenamed) != 0,
                                    mustRescan: rescan))
        }
        guard !events.isEmpty else { return }
        let handler = handler
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isStopped else { return }
            MainActor.assumeIsolated { handler(events) }
        }
    }

    /// FSEvents reports resolved paths. `resolvingSymlinksInPath` strips `/private` again, so
    /// it can't be used to match them; `realpath` gives the same spelling as FSEvents.
    static func realPath(_ url: URL) -> String {
        let path = FileNode.canonical(url).path(percentEncoded: false)
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private func map(_ path: String) -> URL? {
        for root in roots {
            if path == root.resolved { return root.given }
            if path.hasPrefix(root.resolved + "/") {
                return FileNode.canonical(URL(filePath: root.given.path + path.dropFirst(root.resolved.count)))
            }
        }
        return nil
    }
}
#else
/// No live watching on iPad yet (plan step 5 keeps local Projects current there), so there is
/// never a watcher; callers already treat a nil watcher as "refresh on demand".
public final class FolderWatcher: Sendable {
    public init?(folders: [URL], latency: TimeInterval = 0.1, handler: @escaping @MainActor ([DiskEvent]) -> Void) {
        return nil
    }

    public func stop() {}
}
#endif
