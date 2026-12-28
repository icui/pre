import AppKit
import Combine
import EditorCore
import SwiftUI
import UniformTypeIdentifiers

/// Where a file preview is being displayed.
enum FilePreviewPresentation: Equatable {
    /// Full file pane or floating popup card.
    case pane
    /// Compact inspector or trailing column inside `FileExplorer`.
    case explorer
}

/// Snapshot of what a renderer should display.
struct FilePreviewSource: Equatable {
    let url: URL
    let contentType: UTType?
    /// Live in-memory text when an open `FileBuffer` backs this file; `nil` to read from disk.
    let liveText: String?
    /// Monotonic token bumped when the underlying buffer or file on disk changes.
    let revision: Int
    /// A host's version: `liveText`, with `url` the file here, or a temporary copy at `url`.
    var isRemote = false
    /// Where relative links and images lead, or nil when those files are only on a host.
    var baseURL: URL?
}

/// Host context passed to every `FilePreviewRenderer`.
@MainActor
struct FilePreviewContext {
    let presentation: FilePreviewPresentation
    let window: WorkspaceWindowModel
    /// True while a Core Animation popup/pane opener owns the card, so heavy AppKit/WebKit/QL views defer mounting.
    let deferNativeView: Bool
    /// Entry ID when rendered inside a pane or popup (for registering pane Find in Page).
    var entryID: SmartEntry.ID? = nil
}

/// Extension point for file preview renderers.
/// New formats (or future plugin/extension renderers) conform to this protocol and register
/// with `FilePreviewRegistry.shared.register(_:)`.
protocol FilePreviewRenderer: Sendable {
    var id: String { get }
    var displayName: String { get }
    /// Higher priority wins when multiple renderers match the same file.
    var priority: Int { get }
    func canPreview(url: URL, contentType: UTType?, presentation: FilePreviewPresentation) -> Bool
    @MainActor func makeView(source: FilePreviewSource, context: FilePreviewContext) -> AnyView
    /// The zoom a pane opens at, or nil when the renderer can't zoom (View › Zoom In/Out stay disabled).
    var defaultZoom: PreviewZoom? { get }
}

extension FilePreviewRenderer {
    var defaultZoom: PreviewZoom? { nil }
}

/// Per-file zoom of preview panes and popups, shared by the status bar buttons and the
/// View › Zoom In / Zoom Out / Reset Zoom commands. Kept in memory only; reopening starts at the default.
@MainActor
final class PreviewZoomStore: ObservableObject {
    @Published private var zooms: [URL: PreviewZoom] = [:]
    /// The scale Fit shows right now, reported by fit-capable renderers; not published.
    private var fitScales: [URL: Double] = [:]

    func zoom(for url: URL, default initial: PreviewZoom) -> PreviewZoom {
        zooms[url] ?? initial
    }

    func set(_ zoom: PreviewZoom, for url: URL, default initial: PreviewZoom) {
        let current = self.zoom(for: url, default: initial)
        if case .scale(let a) = current, case .scale(let b) = zoom, abs(a - b) < 0.0001 { return }
        if current == zoom { return }
        zooms[url] = zoom == initial ? nil : zoom
    }

    func setFitScale(_ scale: Double?, for url: URL) {
        fitScales[url] = scale
    }

    func zoomIn(_ url: URL, default initial: PreviewZoom) {
        set(zoom(for: url, default: initial).zoomedIn(fitScale: fitScales[url]), for: url, default: initial)
    }

    func zoomOut(_ url: URL, default initial: PreviewZoom) {
        set(zoom(for: url, default: initial).zoomedOut(fitScale: fitScales[url]), for: url, default: initial)
    }

    func reset(_ url: URL, default initial: PreviewZoom) {
        set(initial, for: url, default: initial)
    }
}

/// Central registry mapping files to preview renderers by priority.
@MainActor
final class FilePreviewRegistry {
    static let shared = FilePreviewRegistry.makeDefault()

    private(set) var renderers: [any FilePreviewRenderer] = []
    private let fallback: any FilePreviewRenderer = QuickLookPreviewRenderer()

    init(renderers: [any FilePreviewRenderer]) {
        self.renderers = renderers.sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            return lhs.id < rhs.id
        }
    }

    /// Registers or replaces a renderer by `id`, keeping priority order.
    func register(_ renderer: any FilePreviewRenderer) {
        renderers.removeAll { $0.id == renderer.id }
        renderers.append(renderer)
        renderers.sort { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            return lhs.id < rhs.id
        }
    }

    func renderer(for url: URL, contentType: UTType? = nil, presentation: FilePreviewPresentation) -> any FilePreviewRenderer {
        let resolved = contentType ?? FilePreviewCatalog.contentType(for: url)
        return renderers.first { $0.canPreview(url: url, contentType: resolved, presentation: presentation) } ?? fallback
    }

    private static func makeDefault() -> FilePreviewRegistry {
        FilePreviewRegistry(renderers: [
            MarkdownPreviewRenderer(),
            SVGPreviewRenderer(),
            HTMLPreviewRenderer(),
            CSVPreviewRenderer(),
            PDFPreviewRenderer(),
            ImagePreviewRenderer(),
            ExplorerCodePreviewRenderer(),
            QuickLookPreviewRenderer()
        ])
    }
}

/// Observes live `FileBuffer` edits and disk modification timestamps for a previewed URL.
@MainActor
final class FilePreviewObserver: ObservableObject {
    @Published private(set) var liveText: String?
    @Published private(set) var revision: Int = 0

    private var observedURL: URL?
    private weak var observedBuffer: FileBuffer?
    private var textObserver: NSObjectProtocol?
    private var debounceTask: Task<Void, Never>?
    private var diskCheckTimer: Timer?
    private var lastDiskModDate: Date?

    isolated deinit {
        if let textObserver { NotificationCenter.default.removeObserver(textObserver) }
        debounceTask?.cancel()
        diskCheckTimer?.invalidate()
    }

    func bind(url: URL, buffer: FileBuffer?) {
        let canonical = FileNode.canonical(url)
        if observedURL == canonical && observedBuffer === buffer {
            return
        }
        teardown()
        observedURL = canonical
        observedBuffer = buffer
        lastDiskModDate = Self.modificationDate(for: canonical)

        if let buffer, buffer.failure == nil {
            liveText = buffer.storage.string
            textObserver = NotificationCenter.default.addObserver(
                forName: NSTextStorage.didProcessEditingNotification,
                object: buffer.storage,
                queue: .main
            ) { [weak self, weak buffer] _ in
                Task { @MainActor [weak self, weak buffer] in
                    guard let self, let buffer else { return }
                    self.scheduleLiveUpdate(from: buffer)
                }
            }
        } else {
            liveText = nil
        }

        // Lightweight poll for external disk modifications (e.g. an agent regenerating a PDF/image).
        diskCheckTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.checkDiskChange()
            }
        }
        revision += 1
    }

    func forceRefresh() {
        if let observedBuffer, observedBuffer.failure == nil {
            liveText = observedBuffer.storage.string
        }
        if let observedURL {
            lastDiskModDate = Self.modificationDate(for: observedURL)
        }
        revision += 1
    }

    private func scheduleLiveUpdate(from buffer: FileBuffer) {
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self, weak buffer] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self, let buffer else { return }
            self.liveText = buffer.storage.string
            self.revision += 1
        }
    }

    private func checkDiskChange() {
        guard let url = observedURL else { return }
        let mod = Self.modificationDate(for: url)
        if mod != lastDiskModDate {
            lastDiskModDate = mod
            if let buffer = observedBuffer, buffer.failure == nil {
                liveText = buffer.storage.string
            }
            revision += 1
        }
    }

    private func teardown() {
        if let textObserver { NotificationCenter.default.removeObserver(textObserver) }
        textObserver = nil
        debounceTask?.cancel()
        debounceTask = nil
        diskCheckTimer?.invalidate()
        diskCheckTimer = nil
    }

    private static func modificationDate(for url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }
}

/// Top-level preview view used by both `MainArea` (file panes/popups) and `FileExplorer`.
struct FilePreviewHostView: View {
    let url: URL
    let buffer: FileBuffer?
    let presentation: FilePreviewPresentation
    @ObservedObject var window: WorkspaceWindowModel
    var deferNativeView: Bool = false
    var entryID: SmartEntry.ID? = nil

    @StateObject private var observer = FilePreviewObserver()

    var body: some View {
        let canonical = FileNode.canonical(url)
        let contentType = FilePreviewCatalog.contentType(for: canonical)
        let renderer = FilePreviewRegistry.shared.renderer(
            for: canonical,
            contentType: contentType,
            presentation: presentation
        )
        let liveText = observer.liveText ?? (buffer?.failure == nil ? buffer?.storage.string : nil)
        let source = FilePreviewSource(
            url: canonical,
            contentType: contentType,
            liveText: liveText,
            revision: observer.revision,
            baseURL: canonical.deletingLastPathComponent()
        )
        let context = FilePreviewContext(
            presentation: presentation,
            window: window,
            deferNativeView: deferNativeView,
            entryID: entryID
        )

        renderer.makeView(source: source, context: context)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear {
                observer.bind(url: canonical, buffer: buffer)
            }
            .onChange(of: canonical) { _, newURL in
                observer.bind(url: newURL, buffer: buffer)
            }
            .onChange(of: buffer.map(ObjectIdentifier.init)) { _, _ in
                observer.bind(url: canonical, buffer: buffer)
            }
    }
}
