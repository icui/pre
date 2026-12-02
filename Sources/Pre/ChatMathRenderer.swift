import AppKit
import WebKit

/// Typesets chat display equations with KaTeX in one hidden web view and hands back snapshots,
/// so a chat shows plain images instead of a web view per equation. Images are cached per
/// equation and appearance; `nil` means KaTeX rejected the LaTeX (or its files are missing) and
/// the caller shows the text conversion instead.
@MainActor
final class KaTeXRenderer: NSObject, WKNavigationDelegate {
    static let shared = KaTeXRenderer()

    struct Key: Hashable {
        let latex: String
        let dark: Bool

        fileprivate var cacheKey: NSString { "\(dark ? "d" : "l")\(latex)" as NSString }
    }

    /// The CSS pixel size equations are typeset at (KaTeX scales its own text to 1.21×).
    static let fontSize: CGFloat = NSFont.systemFontSize + 1

    /// Bounded by pixel memory; an evicted equation is typeset again the next time it's shown.
    private let cache: NSCache<NSString, Rendered> = {
        let cache = NSCache<NSString, Rendered>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    /// A finished result: `image` is nil when KaTeX rejected the LaTeX.
    private final class Rendered {
        let image: NSImage?
        init(_ image: NSImage?) { self.image = image }
    }
    private var inFlight: [Key: Task<NSImage?, Never>] = [:]
    private var tail: Task<Void, Never>?
    private var webView: WKWebView?
    private var window: NSWindow?
    private var pageLoad: Task<Bool, Never>?
    private var loadContinuation: CheckedContinuation<Bool, Never>?

    /// The finished result if there is one: `.some(nil)` for an equation KaTeX rejected.
    func cached(_ key: Key) -> NSImage?? { cache.object(forKey: key.cacheKey).map(\.image) }

    func render(_ key: Key) async -> NSImage? {
        if let done = cached(key) { return done }
        if let running = inFlight[key] { return await running.value }
        let previous = tail
        let task = Task { @MainActor in
            await previous?.value
            return await self.draw(key)
        }
        inFlight[key] = task
        tail = Task { _ = await task.value }
        let image = await task.value
        let pixels = image?.representations.map { $0.pixelsWide * $0.pixelsHigh }.max() ?? 0
        cache.setObject(Rendered(image), forKey: key.cacheKey, cost: pixels * 4)
        inFlight[key] = nil
        return image
    }

    private func draw(_ key: Key) async -> NSImage? {
        guard let webView = await loadedWebView() else { return nil }
        let script = """
            const el = document.getElementById('math');
            el.style.color = color;
            el.style.fontSize = size + 'px';
            try {
                katex.render(latex, el, { displayMode: true, throwOnError: true, output: 'html' });
            } catch (e) {
                return { error: String(e.message || e) };
            }
            // Faces load lazily, so `document.fonts.ready` alone can resolve before the large
            // delimiter fonts are requested. Load every KaTeX face (instant after the first time).
            await Promise.all([...document.fonts].map(f => f.load().catch(() => null)));
            await document.fonts.ready;
            const r = el.getBoundingClientRect();
            return { width: Math.ceil(r.width), height: Math.ceil(r.height) };
            """
        let result = try? await webView.callAsyncJavaScript(
            script,
            arguments: ["latex": key.latex, "color": Self.cssColor(dark: key.dark), "size": Double(Self.fontSize)],
            contentWorld: .page)
        guard let box = result as? [String: Any],
              let width = (box["width"] as? NSNumber)?.doubleValue,
              let height = (box["height"] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return nil }
        let configuration = WKSnapshotConfiguration()
        configuration.rect = CGRect(x: 0, y: 0, width: width, height: height)
        configuration.afterScreenUpdates = true
        return try? await webView.takeSnapshot(configuration: configuration)
    }

    private func loadedWebView() async -> WKWebView? {
        if pageLoad == nil {
            pageLoad = Task { @MainActor in await self.loadPage() }
        }
        return await pageLoad?.value == true ? webView : nil
    }

    private func loadPage() async -> Bool {
        guard let folder = Bundle.main.resourceURL?.appendingPathComponent("KaTeX"),
              FileManager.default.fileExists(atPath: folder.appendingPathComponent("math.html").path)
        else { return false }
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 4000, height: 2000))
        webView.setValue(false, forKey: "drawsBackground")
        webView.navigationDelegate = self
        self.webView = webView
        // WebKit only paints what's on screen, so snapshots need a window: keep a borderless one
        // far off screen, out of the Window menu and Mission Control.
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 4000, height: 2000),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.collectionBehavior = [.transient, .ignoresCycle]
        window.ignoresMouseEvents = true
        window.contentView = webView
        window.orderBack(nil)
        self.window = window
        return await withCheckedContinuation { continuation in
            loadContinuation = continuation
            webView.loadFileURL(folder.appendingPathComponent("math.html"), allowingReadAccessTo: folder)
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated { finishLoad(true) }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated { finishLoad(false) }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                             withError error: Error) {
        MainActor.assumeIsolated { finishLoad(false) }
    }

    private func finishLoad(_ ok: Bool) {
        loadContinuation?.resume(returning: ok)
        loadContinuation = nil
    }

    /// The label colour of the light or dark appearance, as CSS.
    private static func cssColor(dark: Bool) -> String {
        var color = NSColor.black
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            color = NSColor.labelColor.usingColorSpace(.sRGB) ?? .black
        }
        return String(format: "rgba(%d, %d, %d, %.3f)", Int(color.redComponent * 255),
                      Int(color.greenComponent * 255), Int(color.blueComponent * 255), color.alphaComponent)
    }
}
