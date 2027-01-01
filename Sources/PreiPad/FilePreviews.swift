#if os(iOS)
import EditorCore
import PDFKit
import PreCore
import PreWorkspaceUI
import QuickLook
import SwiftUI
import UniformTypeIdentifiers
import WebKit

// Previews of the formats the Mac app renders itself (`FilePreviewRegistry`). Any other format goes
// to Quick Look, which includes the preview extensions of installed apps.

/// A text file's preview, from the text as edited or a host's version of it.
struct TextFilePreview: View {
    @EnvironmentObject private var model: IPadModel
    let url: URL
    let text: String
    /// Where a page's images, styles and scripts may come from; nil when they're only on a host.
    let root: URL?
    /// The text is a host's version.
    var isRemote = false

    var body: some View {
        if model.isPatch(url) {
            DiffPreview(text: text, prefersSplit: model.settings.string(for: .editorDiffLayout) != "unified")
        } else {
            switch FilePreviewCatalog.builtIn.descriptor(for: url)?.id {
            case "svg": SVGPreview(url: url, text: text, root: root)
            case "html": HTMLPreview(url: url, text: text, root: root, isRemote: isRemote)
            case "csv": CSVPreview(url: url, text: text)
            default: MarkdownPreview(text: text)
            }
        }
    }
}

/// A file that opens as a preview rather than text. `modified` reloads it when the file changes.
struct BinaryFilePreview: View {
    let url: URL
    let modified: Date?

    var body: some View {
        switch FilePreviewCatalog.builtIn.descriptor(for: url)?.id {
        case "pdf": PDFPreview(url: url, modified: modified)
        case "image": ImagePreview(url: url, modified: modified)
        default: QuickLookPreview(url: url, modified: modified)
        }
    }
}

private struct ShareFileButton: View {
    let url: URL

    var body: some View {
        ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
            .buttonStyle(FlatToolbarButtonStyle())
            .accessibilityLabel("Share")
    }
}

private struct TransparencyGridButton: View {
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            Image(systemName: isOn ? "checkerboard.rectangle" : "square")
        }
        .buttonStyle(FlatToolbarButtonStyle(isSelected: isOn))
        .accessibilityLabel("Toggle Transparency Grid")
    }
}

// MARK: - SVG and HTML

private struct SVGPreview: View {
    let url: URL
    let text: String
    let root: URL?
    @State private var showsGrid = true

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if showsGrid { TransparencyCheckerboard() }
                PreviewWebView(url: url, html: SVGPreviewPage.html(text), root: root, isTransparent: true)
            }
            PreviewStatusBar {
                Text("SVG")
                Spacer()
                TransparencyGridButton(isOn: $showsGrid)
            }
        }
    }
}

private struct HTMLPreview: View {
    let url: URL
    let text: String
    let root: URL?
    let isRemote: Bool
    @State private var reload = 0

    var body: some View {
        VStack(spacing: 0) {
            PreviewWebView(url: url, html: text, root: root, isTransparent: false, reload: reload)
            PreviewStatusBar {
                Text("HTML")
                if isRemote, root != nil { LocalPageFilesNote() }
                Spacer()
                Button { reload += 1 } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(FlatToolbarButtonStyle())
                    .accessibilityLabel("Reload Preview")
            }
        }
    }
}

private struct PreviewWebView: UIViewRepresentable {
    let url: URL
    let html: String
    let root: URL?
    let isTransparent: Bool
    var reload = 0

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(context.coordinator.files, forURLScheme: ProjectPageFiles.scheme)
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        if isTransparent {
            view.isOpaque = false
            view.backgroundColor = .clear
            view.scrollView.backgroundColor = .clear
        }
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        let shown = Coordinator.Shown(url: url, html: html, reload: reload)
        guard context.coordinator.shown != shown else { return }
        context.coordinator.shown = shown
        if let page = context.coordinator.files.show(html, at: url, in: root) { view.load(URLRequest(url: page)) }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        struct Shown: Equatable {
            let url: URL
            let html: String
            let reload: Int
        }
        let files = ProjectPageFiles()
        var shown: Shown?

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .linkActivated, let url = action.request.url,
               ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                UIApplication.shared.open(url)
                return decisionHandler(.cancel)
            }
            decisionHandler(.allow)
        }
    }
}

/// Serves a previewed page and the project files it refers to. A page loaded as a string can't read
/// files next to it on iPadOS, and loading the file itself would leave out unsaved edits.
private final class ProjectPageFiles: NSObject, WKURLSchemeHandler {
    static let scheme = "pre-preview"
    private var root: URL?
    private var pagePath = ""
    private var html = ""
    private var loads: [ObjectIdentifier: Task<Void, Never>] = [:]

    /// Sets the page to serve and returns its address.
    func show(_ html: String, at url: URL, in root: URL?) -> URL? {
        self.html = html
        self.root = root?.resolvingSymlinksInPath()
        let path = root.flatMap { FileNode.relativePath(of: url, from: $0) } ?? url.lastPathComponent
        pagePath = "/" + path
        var address = URLComponents()
        address.scheme = Self.scheme
        address.host = "project"
        address.path = pagePath
        return address.url
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return task.didFailWithError(URLError(.badURL)) }
        let path = url.path(percentEncoded: false)
        if path == pagePath {
            let data = Data(html.utf8)
            task.didReceive(Self.response(url, type: "text/html; charset=utf-8", length: data.count))
            task.didReceive(data)
            return task.didFinish()
        }
        guard let root else { return task.didFailWithError(URLError(.fileDoesNotExist)) }
        let id = ObjectIdentifier(task)
        // Read in pieces off the main thread: a page can refer to a large video.
        loads[id] = Task {
            defer { loads[id] = nil }
            do {
                let (file, type, length) = try await Task.detached { try Self.open(path, in: root) }.value
                // WebKit raises an exception if a stopped task hears anything more.
                guard !Task.isCancelled else { return }
                task.didReceive(Self.response(url, type: type, length: length))
                while let piece = try await Task.detached(operation: { try file.read(upToCount: 1 << 20) }).value, !piece.isEmpty {
                    guard !Task.isCancelled else { return }
                    task.didReceive(piece)
                }
                guard !Task.isCancelled else { return }
                task.didFinish()
            } catch {
                if !Task.isCancelled { task.didFailWithError(error) }
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        loads[ObjectIdentifier(task)]?.cancel()
    }

    private static func response(_ url: URL, type: String, length: Int) -> URLResponse {
        HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                        headerFields: ["Content-Type": type, "Content-Length": String(length)])!
    }

    nonisolated private static func open(_ path: String, in root: URL) throws -> (FileHandle, type: String, length: Int) {
        let file = root.appending(path: path).resolvingSymlinksInPath()
        // Only downloaded files inside the project: reading any other would block or leave it.
        guard file.path.hasPrefix(root.path + "/"), CoordinatedFiles.availability(of: file) != .notDownloaded,
              let length = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw URLError(.fileDoesNotExist) }
        return (try FileHandle(forReadingFrom: file),
                UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream", length)
    }
}

// MARK: - CSV and TSV

private struct CSVPreview: View {
    let url: URL
    let text: String
    @State private var table: CSVTableParser.Table?

    var body: some View {
        Group {
            if let table, !table.headers.isEmpty {
                VStack(spacing: 0) {
                    CSVTableGrid(table: table)
                    PreviewStatusBar {
                        CSVTableSummary(table: table, url: url)
                        Spacer()
                    }
                }
            } else if table != nil {
                Text("Empty table").foregroundStyle(.paneSecondary)
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: text) {
            let parsed = await Task.detached { [text, url] in CSVTableParser.parse(text, for: url) }.value
            if !Task.isCancelled { table = parsed }
        }
    }
}

// MARK: - PDF

private struct PDFPreview: View {
    let url: URL
    let modified: Date?
    @State private var page = 0
    @State private var pageCount: Int?
    @StateObject private var find = PDFFindController()

    var body: some View {
        FindPane(find, title: "Find in PDF") {
            PDFPages(url: url, modified: modified, find: find) { page = $0; pageCount = $1 }
                .overlay {
                    if pageCount == 0 { ContentUnavailableView("Can’t Open PDF", systemImage: "doc.richtext") }
                }
            PreviewStatusBar {
                if let pageCount, pageCount > 0 {
                    Text("Page \(page) of \(pageCount)").monospacedDigit()
                } else {
                    Text("PDF")
                }
                if let bytes = fileByteSize(url) {
                    Text("·")
                    Text(formatByteSize(bytes))
                }
                Spacer()
                ShareFileButton(url: url)
            }
        }
    }
}

private struct PDFPages: UIViewRepresentable {
    let url: URL
    let modified: Date?
    let find: PDFFindController
    let onPage: (Int, Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.backgroundColor = .clear
        find.attach(pdfView: view)
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.pageChanged),
                                               name: .PDFViewPageChanged, object: view)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onPage = onPage
        guard coordinator.shown?.url != url || coordinator.shown?.modified != modified else { return }
        coordinator.shown = (url, modified)
        view.document = PDFDocument(url: url)
        // After this update, so the page count doesn't change state mid-render.
        DispatchQueue.main.async { [find] in
            coordinator.report(view)
            find.documentDidReload()
        }
    }

    @MainActor final class Coordinator: NSObject {
        var shown: (url: URL, modified: Date?)?
        var onPage: (Int, Int) -> Void = { _, _ in }

        @objc func pageChanged(_ note: Notification) {
            if let view = note.object as? PDFView { report(view) }
        }

        func report(_ view: PDFView) {
            let page = view.currentPage.flatMap { view.document?.index(for: $0) } ?? 0
            onPage(page + 1, view.document?.pageCount ?? 0)
        }
    }
}

// MARK: - Images

private struct ImagePreview: View {
    let url: URL
    let modified: Date?
    @State private var image: UIImage?
    @State private var failed = false
    @State private var showsGrid = true

    var body: some View {
        if failed {
            // An image format UIKit can't decode, such as Illustrator.
            QuickLookPreview(url: url, modified: modified)
        } else {
            VStack(spacing: 0) {
                ZStack {
                    if showsGrid { TransparencyCheckerboard() }
                    if let image { ZoomingImage(image: image) } else { ProgressView() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                PreviewStatusBar {
                    if let image {
                        Text(verbatim: "\(Int(image.size.width * image.scale)) × \(Int(image.size.height * image.scale))")
                            .monospacedDigit()
                        Text("·")
                    }
                    Text(url.pathExtension.uppercased())
                    if let bytes = fileByteSize(url) {
                        Text("·")
                        Text(formatByteSize(bytes))
                    }
                    Spacer()
                    TransparencyGridButton(isOn: $showsGrid)
                    ShareFileButton(url: url)
                }
            }
            .task(id: [url.path, "\(modified?.timeIntervalSinceReferenceDate ?? 0)"]) {
                // From data at scale 1: a path ending in “@2x” would halve the size.
                let loaded = await Task.detached { [url] in (try? Data(contentsOf: url)).flatMap { UIImage(data: $0) } }.value
                guard !Task.isCancelled else { return }
                image = loaded
                failed = loaded == nil
            }
        }
    }
}

private struct ZoomingImage: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> ZoomingImageView { ZoomingImageView() }

    func updateUIView(_ view: ZoomingImageView, context: Context) {
        if view.image !== image { view.image = image }
    }
}

/// Opens fitted with a margin. Pinch to zoom, or double-tap to switch between Fit and actual size.
private final class ZoomingImageView: UIScrollView, UIScrollViewDelegate {
    private let imageView = UIImageView()
    private var fittedSize: CGSize?

    var image: UIImage? {
        didSet {
            // The old limits would keep the old scale.
            minimumZoomScale = 1
            maximumZoomScale = 1
            zoomScale = 1
            imageView.image = image
            imageView.frame = CGRect(origin: .zero, size: image?.size ?? .zero)
            contentSize = imageView.frame.size
            fittedSize = nil
            setNeedsLayout()
        }
    }

    init() {
        super.init(frame: .zero)
        delegate = self
        bouncesZoom = false
        contentInsetAdjustmentBehavior = .never
        addSubview(imageView)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleFit))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        isAccessibilityElement = true
        accessibilityTraits = .image
        accessibilityLabel = "Image"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        if fittedSize != bounds.size, let size = image?.size, size.width > 0, size.height > 0,
           bounds.width > 40, bounds.height > 40 {
            let wasFitted = fittedSize == nil || zoomScale <= minimumZoomScale
            let fit = min((bounds.width - 40) / size.width, (bounds.height - 40) / size.height)
            fittedSize = bounds.size
            minimumZoomScale = fit
            maximumZoomScale = max(8, fit * 4)
            if wasFitted { zoomScale = fit }
        }
        center()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { center() }

    private func center() {
        let x = max(0, (bounds.width - contentSize.width) / 2), y = max(0, (bounds.height - contentSize.height) / 2)
        let inset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        if contentInset != inset { contentInset = inset }
    }

    @objc private func toggleFit(_ tap: UITapGestureRecognizer) {
        guard zoomScale <= minimumZoomScale else { return setZoomScale(minimumZoomScale, animated: true) }
        let point = tap.location(in: imageView), scale = max(1, minimumZoomScale * 2)
        let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
        zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height),
             animated: true)
    }
}

// MARK: - Quick Look

private struct QuickLookPreview: View {
    let url: URL
    let modified: Date?

    var body: some View {
        VStack(spacing: 0) {
            if QLPreviewController.canPreview(url as NSURL) {
                QuickLookController(url: url, modified: modified)
            } else {
                ContentUnavailableView("No Preview", systemImage: "eye.slash",
                                       description: Text("Neither Quick Look nor an installed app can preview “\(url.lastPathComponent)”."))
            }
            PreviewStatusBar {
                Text(FilePreviewCatalog.contentType(for: url)?.localizedDescription ?? "Quick Look")
                if let bytes = fileByteSize(url) {
                    Text("·")
                    Text(formatByteSize(bytes))
                }
                Spacer()
                ShareFileButton(url: url)
            }
        }
    }
}

private struct QuickLookController: UIViewControllerRepresentable {
    let url: URL
    let modified: Date?

    func makeCoordinator() -> Coordinator { Coordinator(url: url, modified: modified) }

    func makeUIViewController(context: Context) -> QuickLookContainer {
        let container = QuickLookContainer()
        container.preview.dataSource = context.coordinator
        return container
    }

    func updateUIViewController(_ container: QuickLookContainer, context: Context) {
        guard context.coordinator.url != url || context.coordinator.modified != modified else { return }
        context.coordinator.url = url
        context.coordinator.modified = modified
        container.preview.reloadData()
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL
        var modified: Date?

        init(url: URL, modified: Date?) {
            self.url = url
            self.modified = modified
        }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem { url as NSURL }
    }
}

private final class QuickLookContainer: UIViewController {
    let preview = QLPreviewController()

    override func loadView() { view = PinchOwningView() }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(preview)
        preview.view.frame = view.bounds
        preview.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(preview.view)
        preview.didMove(toParent: self)
    }
}

/// Content that zooms in another process, where its scroll view can't be seen.
private final class PinchOwningView: UIView {}

extension UIView {
    /// Whether a pinch here zooms a preview rather than minimizing its card. Pinching in on one
    /// that is already zoomed out still minimizes.
    func previewTakesPinch(at point: CGPoint, scale: CGFloat) -> Bool {
        var next = hitTest(point, with: nil)
        while let view = next {
            if view is PinchOwningView { return true }
            if let scroll = view as? UIScrollView, scroll.maximumZoomScale > scroll.minimumZoomScale {
                return scale >= 1 || scroll.zoomScale > scroll.minimumZoomScale + 0.01
            }
            next = view.superview
        }
        return false
    }
}
#endif
