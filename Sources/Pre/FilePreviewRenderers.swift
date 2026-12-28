import AppKit
import EditorCore
import PreWorkspaceUI
import PDFKit
import QuickLookUI
import SwiftUI
import UniformTypeIdentifiers
import WebKit

// MARK: - Shared Preview Chrome

/// Subtle toolbar strip for preview panes (zoom, checkerboard, reload, open externally).
private struct PreviewStatusBar<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                content()
            }
            .font(.caption)
            .foregroundStyle(.paneSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color(nsColor: .entryCardBackground))
        }
    }
}

/// Zoom Out, the zoom level (click: Fit ⇄ 100%, or reset), and Zoom In for a preview pane.
private struct PreviewZoomControls: View {
    @ObservedObject var store: PreviewZoomStore
    let url: URL
    let initial: PreviewZoom

    var body: some View {
        let zoom = store.zoom(for: url, default: initial)
        HStack(spacing: 4) {
            Button { store.zoomOut(url, default: initial) } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .buttonStyle(FlatToolbarButtonStyle())
            .help("Zoom Out")
            .accessibilityLabel("Zoom Out")

            Button(zoom.label) { store.set(zoom.toggled(default: initial), for: url, default: initial) }
                .buttonStyle(FlatToolbarButtonStyle())
                .monospacedDigit()
                .help(zoom == initial ? (initial == .fit ? "Actual Size" : "Reset Zoom")
                      : (initial == .fit ? "Zoom to Fit" : "Reset Zoom"))

            Button { store.zoomIn(url, default: initial) } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .buttonStyle(FlatToolbarButtonStyle())
            .help("Zoom In")
            .accessibilityLabel("Zoom In")
        }
    }
}

/// Light/dark checkerboard pattern for inspecting transparent images and SVGs.
private struct TransparencyCheckerboard: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Canvas { context, size in
            let tile: CGFloat = 10
            let light = colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05)
            let dark = colorScheme == .dark ? Color.white.opacity(0.03) : Color.clear
            let cols = Int(ceil(size.width / tile))
            let rows = Int(ceil(size.height / tile))
            for row in 0..<rows {
                for col in 0..<cols {
                    let rect = CGRect(x: CGFloat(col) * tile, y: CGFloat(row) * tile, width: tile, height: tile)
                    context.fill(Path(rect), with: .color((row + col).isMultiple(of: 2) ? light : dark))
                }
            }
        }
    }
}

private func formatByteSize(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

private func fileByteSize(_ url: URL) -> Int64? {
    guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]), let size = values.fileSize else { return nil }
    return Int64(size)
}

private func loadDiskText(_ url: URL, maxBytes: Int? = nil) -> String? {
    if let maxBytes {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes), !data.isEmpty else { return "" }
        if data.contains(0) { return nil }
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .utf16)
            ?? String(data: data, encoding: .isoLatin1)
    }
    return (try? TextFile.read(url).text)
}

// MARK: - 1. Markdown Renderer

struct MarkdownPreviewRenderer: FilePreviewRenderer {
    let id = "pre.markdown"
    let displayName = "Markdown"
    let priority = 100

    func canPreview(url: URL, contentType: UTType?, presentation: FilePreviewPresentation) -> Bool {
        FilePreviewCatalog.builtIn.descriptor(for: url, contentType: contentType)?.id == "markdown"
    }

    var defaultZoom: PreviewZoom? { .actualSize }

    @MainActor
    func makeView(source: FilePreviewSource, context: FilePreviewContext) -> AnyView {
        AnyView(MarkdownPreviewView(source: source, context: context, zooms: context.window.previewZooms))
    }
}

private enum MarkdownPreviewSegment: Equatable {
    case block(ChatMarkdownBlock)
    case fencedCode(language: String?, code: String)
    case image(alt: String, source: String)
}

private enum MarkdownPreviewParser {
    private static let imageLinePattern = try! NSRegularExpression(
        pattern: #"^\s*!\[([^\]]*)\]\(([^)\s]+)(?:\s+"[^"]*")?\)\s*$"#
    )

    static func parse(_ markdown: String) -> [MarkdownPreviewSegment] {
        let lines = markdown.components(separatedBy: .newlines)
        var segments: [MarkdownPreviewSegment] = []
        var proseBuffer: [String] = []
        var inFence = false
        var fenceMarker = ""
        var fenceLanguage: String?
        var fenceLines: [String] = []

        func flushProse() {
            let chunk = proseBuffer.joined(separator: "\n")
            proseBuffer.removeAll(keepingCapacity: true)
            guard !chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            for block in ChatMarkdownBlock.parse(chunk, math: true) {
                segments.append(.block(block))
            }
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if inFence {
                if trimmed.hasPrefix(fenceMarker) && trimmed.allSatisfy({ $0 == fenceMarker.first }) {
                    segments.append(.fencedCode(language: fenceLanguage, code: fenceLines.joined(separator: "\n")))
                    inFence = false
                    fenceMarker = ""
                    fenceLanguage = nil
                    fenceLines.removeAll(keepingCapacity: true)
                } else {
                    fenceLines.append(line)
                }
                continue
            }

            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let char = trimmed.first!
                let count = trimmed.prefix(while: { $0 == char }).count
                if count >= 3 {
                    flushProse()
                    inFence = true
                    fenceMarker = String(repeating: String(char), count: count)
                    let lang = trimmed.dropFirst(count).trimmingCharacters(in: .whitespaces)
                    fenceLanguage = lang.isEmpty ? nil : lang
                    continue
                }
            }

            let nsLine = line as NSString
            if let match = imageLinePattern.firstMatch(in: line, range: NSRange(location: 0, length: nsLine.length)),
               match.numberOfRanges >= 3 {
                flushProse()
                let alt = nsLine.substring(with: match.range(at: 1))
                let src = nsLine.substring(with: match.range(at: 2))
                segments.append(.image(alt: alt, source: src))
                continue
            }

            proseBuffer.append(line)
        }

        if inFence {
            segments.append(.fencedCode(language: fenceLanguage, code: fenceLines.joined(separator: "\n")))
        } else {
            flushProse()
        }
        return segments
    }
}

private struct MarkdownPreviewView: View {
    let source: FilePreviewSource
    let context: FilePreviewContext
    @ObservedObject var zooms: PreviewZoomStore

    fileprivate final class StateModel: ObservableObject {
        @Published var segments: [MarkdownPreviewSegment] = []
        @Published var isEmpty = false
        var lastKey: String = ""

        init(source: FilePreviewSource) {
            load(source)
        }

        @discardableResult
        func load(_ source: FilePreviewSource) -> Bool {
            let text = source.liveText ?? loadDiskText(source.url) ?? ""
            let key = "\(source.url.path)|\(source.revision)|\(text.hashValue)"
            guard lastKey != key else { return false }
            lastKey = key
            isEmpty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            segments = isEmpty ? [] : MarkdownPreviewParser.parse(text)
            return true
        }
    }

    @StateObject private var state: StateModel
    @StateObject private var findController = SegmentedFindController()

    init(source: FilePreviewSource, context: FilePreviewContext, zooms: PreviewZoomStore) {
        self.source = source
        self.context = context
        self.zooms = zooms
        _state = StateObject(wrappedValue: StateModel(source: source))
    }

    var body: some View {
        let content = MarkdownPreviewContent(
            source: source,
            context: context,
            zooms: zooms,
            state: state,
            findController: findController,
            findState: findController.findState
        )
        if context.presentation == .pane, let entryID = context.entryID {
            content.registerPaneFind(findController, entryID: entryID, in: context.window)
        } else {
            content
        }
    }
}

private struct MarkdownPreviewContent: View {
    let source: FilePreviewSource
    let context: FilePreviewContext
    @ObservedObject var zooms: PreviewZoomStore
    @ObservedObject var state: MarkdownPreviewView.StateModel
    @ObservedObject var findController: SegmentedFindController
    @ObservedObject var findState: EditorFindState

    /// Text scale: the pane's zoom; the explorer column always shows 100%.
    private var scale: Double {
        context.presentation == .pane
            ? zooms.zoom(for: source.url, default: .actualSize).effectiveScale(fitScale: nil) : 1
    }

    /// A text style's system size times the zoom, so zoomed text reflows instead of scaling as a picture.
    private func font(_ style: NSFont.TextStyle, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: NSFont.preferredFont(forTextStyle: style).pointSize * scale, weight: weight, design: design)
    }

    var body: some View {
        let _ = findController.highlightRevision
        let padding: CGFloat = context.presentation == .explorer ? 12 : 20
        VStack(spacing: 0) {
            if context.presentation == .pane, findState.isPresented {
                EditorFindBar(buffer: findController, state: findState, title: "Find in Preview")
                Divider()
            }
            ScrollViewReader { proxy in
                ScrollView {
                    if state.isEmpty {
                        Text("Empty Markdown file")
                            .foregroundStyle(.paneSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(padding)
                    } else {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(state.segments.indices, id: \.self) { index in
                                segmentView(state.segments[index], index: index)
                            }
                        }
                        .font(font(.body))
                        .popupSafeTextSelection()
                        .padding(padding)
                        .frame(maxWidth: context.presentation == .pane ? 820 * scale : .infinity, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .onChange(of: findController.scrollRequest) {
                    if let target = findController.activeMatchTarget {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            proxy.scrollTo(target, anchor: .center)
                        }
                    }
                }
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            handleLink(url)
        })
        .onAppear {
            state.load(source)
            syncFindSegments()
        }
        .onChange(of: source) { _, _ in
            if state.load(source) {
                syncFindSegments()
            }
        }
    }

    private func syncFindSegments() {
        findController.findDisplayName = source.url.lastPathComponent
        var structured: [SegmentedFindController.Segment] = []
        for (index, segment) in state.segments.enumerated() {
            switch segment {
            case let .block(block):
                structured.append(contentsOf: block.findSegments(blockIndex: index))
            case let .fencedCode(_, code):
                structured.append(MarkdownCodeChunks.segment(for: code, blockIndex: index))
            case let .image(alt, _):
                structured.append(SegmentedFindController.Segment(
                    id: AnyHashable(MarkdownFindTarget.block(index)),
                    text: alt
                ))
            }
        }
        findController.structuredSegments = { structured }
        if findState.isPresented {
            findController.updateFindMatches(jumpToNearest: false)
        }
    }

    private func handleLink(_ url: URL) -> OpenURLAction.Result {
        if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" || scheme == "mailto" {
            NSWorkspace.shared.open(url)
            return .handled
        }
        // Resolve relative workspace/file links directly inside Pre.
        guard let baseDir = source.baseURL else {
            context.window.presentRunError(title: "That File Is on the Host", message: "Pre can’t open file links in a preview of a file outside the synced copy.")
            return .handled
        }
        let target: URL
        if url.isFileURL {
            target = url
        } else {
            let path = url.path.removingPercentEncoding ?? url.path
            target = URL(filePath: path, relativeTo: baseDir).standardizedFileURL
        }
        if FileManager.default.fileExists(atPath: target.path) {
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir)
            if isDir.boolValue {
                context.window.openFolder(target)
            } else {
                context.window.openFile(target, relativeTo: context.window.containingFolder(of: target))
            }
            return .handled
        }
        return .systemAction
    }

    @ViewBuilder
    private func segmentView(_ segment: MarkdownPreviewSegment, index: Int) -> some View {
        switch segment {
        case let .block(block):
            blockView(block, index: index)
        case let .fencedCode(language, code):
            let chunks = MarkdownCodeChunks.chunks(for: code)
            let blockTarget = AnyHashable(MarkdownFindTarget.block(index))
            VStack(alignment: .leading, spacing: 0) {
                if let language, !language.isEmpty {
                    Text(language)
                        .font(font(.caption2, design: .monospaced))
                        .foregroundStyle(.paneSecondary)
                        .padding(.horizontal, 10)
                        .padding(.top, 6)
                }
                ScrollView(.horizontal, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(chunks, id: \.index) { chunk in
                            Text(findController.highlighted(AttributedString(chunk.text), id: blockTarget, sliceUTF16Range: chunk.utf16Range))
                                .font(font(.callout, design: .monospaced))
                                .id(AnyHashable(MarkdownFindTarget.codeChunk(block: index, chunk: chunk.index)))
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        case let .image(alt, src):
            MarkdownLocalImageView(alt: alt, source: src, baseURL: source.baseURL, scale: scale)
                .id(AnyHashable(MarkdownFindTarget.block(index)))
        }
    }

    @ViewBuilder
    private func blockView(_ block: ChatMarkdownBlock, index: Int) -> some View {
        let blockTarget = AnyHashable(MarkdownFindTarget.block(index))
        switch block {
        case let .heading(text, level):
            Text(findController.highlighted(text, id: blockTarget))
                .font(level == 1 ? font(.title1) : (level == 2 ? font(.title2, weight: .semibold)
                      : (level == 3 ? font(.title3, weight: .semibold) : font(.headline, weight: .bold))))
                .padding(.top, level == 1 ? 2 : (level == 2 ? 8 : 4))
                .accessibilityAddTraits(.isHeader)
                .id(blockTarget)
        case let .paragraph(text, quoteDepth):
            quoted(depth: quoteDepth) {
                Text(findController.highlighted(text, id: blockTarget)).fixedSize(horizontal: false, vertical: true)
            }
            .id(blockTarget)
        case let .listItem(text, marker, checked, depth, quoteDepth):
            quoted(depth: quoteDepth) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let checked {
                        if let marker, marker != "•" {
                            Text(marker)
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 18, alignment: .trailing)
                        }
                        Image(systemName: checked ? "checkmark.square.fill" : "square")
                            .foregroundStyle(checked ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                            .frame(minWidth: 14, alignment: .center)
                            .accessibilityLabel(checked ? "Checked" : "Unchecked")
                    } else {
                        Text(marker ?? "")
                            .foregroundStyle(.secondary)
                            .frame(minWidth: marker == "•" ? 10 : 18, alignment: .trailing)
                    }
                    Text(findController.highlighted(text, id: blockTarget)).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, CGFloat(max(depth - 1, 0)) * 16)
            }
            .id(blockTarget)
        case let .table(header, rows):
            ScrollView(.horizontal, showsIndicators: true) {
                Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 6) {
                    if !header.isEmpty {
                        GridRow {
                            ForEach(header.indices, id: \.self) { col in
                                let target = AnyHashable(MarkdownFindTarget.tableHeader(block: index, col: col))
                                Text(findController.highlighted(header[col], id: target))
                                    .bold()
                                    .id(target)
                            }
                        }
                        Divider()
                    }
                    ForEach(rows.indices, id: \.self) { row in
                        GridRow {
                            ForEach(rows[row].indices, id: \.self) { col in
                                let target = AnyHashable(MarkdownFindTarget.tableCell(block: index, row: row, col: col))
                                Text(findController.highlighted(rows[row][col], id: target))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .id(target)
                            }
                        }
                    }
                }
                .padding(10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.separator))
        case let .code(text):
            let chunks = MarkdownCodeChunks.chunks(for: text)
            ScrollView(.horizontal, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(chunks, id: \.index) { chunk in
                        Text(findController.highlighted(AttributedString(chunk.text), id: blockTarget, sliceUTF16Range: chunk.utf16Range))
                            .font(font(.callout, design: .monospaced))
                            .id(AnyHashable(MarkdownFindTarget.codeChunk(block: index, chunk: chunk.index)))
                    }
                }
                .padding(10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        case .rule:
            Divider().padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func quoted<Content: View>(depth: Int, @ViewBuilder content: () -> Content) -> some View {
        if depth > 0 {
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(.separator)
                    .frame(width: 3)
                content().foregroundStyle(.secondary)
            }
            .padding(.leading, CGFloat(max(depth - 1, 0)) * 12)
        } else {
            content()
        }
    }
}

private struct MarkdownLocalImageView: View {
    let alt: String
    let source: String
    let baseURL: URL?
    var scale: Double = 1

    private final class Loader: ObservableObject {
        @Published var image: NSImage?
        @Published var loadedKey: String = ""

        init(baseURL: URL?, source: String) {
            load(baseURL: baseURL, source: source)
        }

        func load(baseURL: URL?, source: String) {
            let key = "\(baseURL?.path ?? "")|\(source)"
            guard loadedKey != key else { return }
            loadedKey = key
            guard let baseURL, !source.hasPrefix("http://"), !source.hasPrefix("https://") else {
                image = nil
                return
            }
            let cleaned = source.removingPercentEncoding ?? source
            let resolved = URL(filePath: cleaned, relativeTo: baseURL).standardizedFileURL
            guard FileManager.default.fileExists(atPath: resolved.path) else {
                image = nil
                return
            }
            image = NSImage(contentsOf: resolved)
        }
    }

    @StateObject private var loader: Loader

    init(alt: String, source: String, baseURL: URL?, scale: Double = 1) {
        self.alt = alt
        self.source = source
        self.baseURL = baseURL
        self.scale = scale
        _loader = StateObject(wrappedValue: Loader(baseURL: baseURL, source: source))
    }

    var body: some View {
        Group {
            if let image = loader.image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: min(image.size.width, 760) * scale, maxHeight: 480 * scale, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "photo")
                        .foregroundStyle(.paneSecondary)
                    Text(alt.isEmpty ? source : alt)
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                }
                .padding(8)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
        .onChange(of: source) { _, newSource in loader.load(baseURL: baseURL, source: newSource) }
    }
}

// MARK: - 2. SVG Renderer (WKWebView)

struct SVGPreviewRenderer: FilePreviewRenderer {
    let id = "pre.svg"
    let displayName = "SVG"
    let priority = 100

    func canPreview(url: URL, contentType: UTType?, presentation: FilePreviewPresentation) -> Bool {
        FilePreviewCatalog.builtIn.descriptor(for: url, contentType: contentType)?.id == "svg"
    }

    var defaultZoom: PreviewZoom? { .actualSize }

    @MainActor
    func makeView(source: FilePreviewSource, context: FilePreviewContext) -> AnyView {
        AnyView(SVGPreviewView(source: source, context: context, zooms: context.window.previewZooms))
    }
}

private struct SVGPreviewView: View {
    let source: FilePreviewSource
    let context: FilePreviewContext
    @ObservedObject var zooms: PreviewZoomStore

    private final class StateModel: ObservableObject {
        @Published var showCheckerboard = true
    }

    @StateObject private var state = StateModel()

    private var zoom: Double {
        context.presentation == .pane
            ? zooms.zoom(for: source.url, default: .actualSize).effectiveScale(fitScale: nil) : 1
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if state.showCheckerboard {
                    TransparencyCheckerboard()
                }
                if context.deferNativeView {
                    Color.clear
                } else {
                    let svgMarkup = source.liveText ?? loadDiskText(source.url) ?? ""
                    let wrapped = Self.wrapSVG(svgMarkup, zoom: zoom)
                    PreviewWebView(
                        html: wrapped,
                        baseURL: source.baseURL,
                        revision: source.revision,
                        zoom: zoom,
                        isTransparent: true
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if context.presentation == .pane {
                PreviewStatusBar {
                    Text("SVG")
                    Spacer()
                    Button {
                        state.showCheckerboard.toggle()
                    } label: {
                        Image(systemName: state.showCheckerboard ? "checkerboard.rectangle" : "square")
                    }
                    .buttonStyle(FlatToolbarButtonStyle(isSelected: state.showCheckerboard))
                    .help("Toggle Transparency Grid")
                    .accessibilityLabel("Toggle Transparency Grid")

                    PreviewZoomControls(store: zooms, url: source.url, initial: .actualSize)
                }
            }
        }
    }

    private static func wrapSVG(_ svg: String, zoom: Double) -> String {
        """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <style>
          html, body {
            margin: 0; padding: 16px; width: 100%; height: 100%;
            box-sizing: border-box; background: transparent;
            display: flex; align-items: center; justify-content: center;
            overflow: auto;
          }
          .svg-stage {
            transform: scale(\(zoom));
            transform-origin: center center;
            display: inline-flex;
            max-width: 100%; max-height: 100%;
          }
          .svg-stage svg {
            max-width: 100%; max-height: calc(100vh - 32px);
            height: auto; width: auto;
          }
        </style>
        </head>
        <body><div class="svg-stage">\(svg)</div></body>
        </html>
        """
    }
}

// MARK: - 3. HTML Renderer (WKWebView)

struct HTMLPreviewRenderer: FilePreviewRenderer {
    let id = "pre.html"
    let displayName = "HTML"
    let priority = 95

    func canPreview(url: URL, contentType: UTType?, presentation: FilePreviewPresentation) -> Bool {
        FilePreviewCatalog.builtIn.descriptor(for: url, contentType: contentType)?.id == "html"
    }

    var defaultZoom: PreviewZoom? { .actualSize }

    @MainActor
    func makeView(source: FilePreviewSource, context: FilePreviewContext) -> AnyView {
        AnyView(HTMLPreviewView(source: source, context: context, zooms: context.window.previewZooms))
    }
}

private struct HTMLPreviewView: View {
    let source: FilePreviewSource
    let context: FilePreviewContext
    @ObservedObject var zooms: PreviewZoomStore

    private final class StateModel: ObservableObject {
        @Published var reloadToken: Int = 0
    }

    @StateObject private var state = StateModel()

    var body: some View {
        VStack(spacing: 0) {
            if context.deferNativeView {
                Color.clear
            } else {
                let html = source.liveText ?? loadDiskText(source.url) ?? ""
                PreviewWebView(
                    html: html,
                    baseURL: source.baseURL,
                    revision: source.revision &+ state.reloadToken,
                    zoom: 1.0,
                    pageZoom: context.presentation == .pane
                        ? zooms.zoom(for: source.url, default: .actualSize).effectiveScale(fitScale: nil) : 1,
                    isTransparent: false
                )
            }
            if context.presentation == .pane {
                PreviewStatusBar {
                    Text("HTML")
                    Spacer()
                    Button {
                        state.reloadToken += 1
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(FlatToolbarButtonStyle())
                    .help("Reload Preview")
                    .accessibilityLabel("Reload Preview")

                    PreviewZoomControls(store: zooms, url: source.url, initial: .actualSize)

                    if !source.isRemote {
                        Button("Open in Browser") {
                            NSWorkspace.shared.open(source.url)
                        }
                        .buttonStyle(.link)
                    }
                }
            }
        }
    }
}

/// Shared `WKWebView` host for HTML and SVG previews.
private struct PreviewWebView: NSViewRepresentable {
    let html: String
    let baseURL: URL?
    let revision: Int
    let zoom: Double
    /// WebKit page zoom (HTML previews); the page keeps its scroll position and isn't reloaded.
    var pageZoom: Double = 1
    let isTransparent: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        if isTransparent {
            webView.setValue(false, forKey: "drawsBackground")
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        if webView.pageZoom != pageZoom { webView.pageZoom = pageZoom }
        let key = "\(baseURL?.path ?? "")|\(revision)|\(zoom)|\(html.hashValue)"
        guard context.coordinator.lastKey != key else { return }
        context.coordinator.lastKey = key
        webView.loadHTMLString(html, baseURL: baseURL)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastKey: String = ""

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
                if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" || scheme == "mailto" {
                    NSWorkspace.shared.open(url)
                    decisionHandler(.cancel)
                    return
                }
            }
            decisionHandler(.allow)
        }
    }
}

// MARK: - 4. CSV / TSV Table Renderer

struct CSVPreviewRenderer: FilePreviewRenderer {
    let id = "pre.csv"
    let displayName = "CSV / TSV"
    let priority = 90

    func canPreview(url: URL, contentType: UTType?, presentation: FilePreviewPresentation) -> Bool {
        FilePreviewCatalog.builtIn.descriptor(for: url, contentType: contentType)?.id == "csv"
    }

    @MainActor
    func makeView(source: FilePreviewSource, context: FilePreviewContext) -> AnyView {
        AnyView(CSVPreviewView(source: source, context: context))
    }
}

private enum CSVTableParser {
    struct Table: Equatable {
        let headers: [String]
        let rows: [[String]]
        let truncated: Bool
    }

    static func parse(_ text: String, delimiter: Character, maxRows: Int = 500) -> Table {
        var rows: [[String]] = []
        var currentRow: [String] = []
        var field = ""
        var inQuotes = false
        var truncated = false

        var iterator = text.makeIterator()
        var nextChar: Character? = iterator.next()

        func finishField() {
            currentRow.append(field)
            field = ""
        }

        func finishRow() {
            finishField()
            if !(currentRow.count == 1 && currentRow[0].isEmpty && rows.isEmpty) {
                rows.append(currentRow)
            }
            currentRow = []
        }

        while let ch = nextChar {
            let peek = iterator.next()
            if inQuotes {
                if ch == "\"" {
                    if peek == "\"" {
                        field.append("\"")
                        nextChar = iterator.next()
                        continue
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(ch)
                }
            } else {
                if ch == "\"" && field.isEmpty {
                    inQuotes = true
                } else if ch == delimiter {
                    finishField()
                } else if ch == "\r" || ch == "\n" {
                    finishRow()
                    if rows.count > maxRows {
                        truncated = true
                        break
                    }
                    if ch == "\r" && peek == "\n" {
                        nextChar = iterator.next()
                        continue
                    }
                } else {
                    field.append(ch)
                }
            }
            nextChar = peek
        }

        if !truncated && (!field.isEmpty || !currentRow.isEmpty) {
            finishRow()
        }

        guard let header = rows.first else {
            return Table(headers: [], rows: [], truncated: false)
        }
        return Table(headers: header, rows: Array(rows.dropFirst()), truncated: truncated)
    }
}

private struct CSVPreviewView: View {
    let source: FilePreviewSource
    let context: FilePreviewContext

    private final class StateModel: ObservableObject {
        @Published var table = CSVTableParser.Table(headers: [], rows: [], truncated: false)
        var lastKey: String = ""

        init(source: FilePreviewSource, presentation: FilePreviewPresentation) {
            load(source, presentation: presentation)
        }

        func load(_ source: FilePreviewSource, presentation: FilePreviewPresentation) {
            let text = source.liveText ?? loadDiskText(source.url, maxBytes: 512_000) ?? ""
            let key = "\(source.url.path)|\(source.revision)|\(text.hashValue)"
            guard lastKey != key else { return }
            lastKey = key
            let delimiter: Character = source.url.pathExtension.lowercased() == "tsv" ? "\t" : ","
            let limit = presentation == .explorer ? 100 : 500
            table = CSVTableParser.parse(text, delimiter: delimiter, maxRows: limit)
        }
    }

    @StateObject private var state: StateModel

    init(source: FilePreviewSource, context: FilePreviewContext) {
        self.source = source
        self.context = context
        _state = StateObject(wrappedValue: StateModel(source: source, presentation: context.presentation))
    }

    var body: some View {
        VStack(spacing: 0) {
            if state.table.headers.isEmpty {
                Text("Empty table")
                    .foregroundStyle(.paneSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView([.horizontal, .vertical]) {
                    let colCount = max(state.table.headers.count, state.table.rows.map(\.count).max() ?? 0)
                    Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                        GridRow {
                            Text("#")
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.paneSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .frame(minWidth: 36, alignment: .trailing)
                            ForEach(0..<colCount, id: \.self) { col in
                                Text(col < state.table.headers.count ? state.table.headers[col] : "")
                                    .font(.callout.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .frame(minWidth: 90, alignment: .leading)
                            }
                        }
                        .background(.fill.quaternary)

                        Divider()

                        ForEach(state.table.rows.indices, id: \.self) { rowIndex in
                            let row = state.table.rows[rowIndex]
                            GridRow {
                                Text("\(rowIndex + 1)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.paneTertiary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .frame(minWidth: 36, alignment: .trailing)
                                ForEach(0..<colCount, id: \.self) { col in
                                    Text(col < row.count ? row[col] : "")
                                        .font(.callout)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 4)
                                        .frame(minWidth: 90, alignment: .leading)
                                }
                            }
                            .background(rowIndex.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.025))
                        }
                    }
                    .popupSafeTextSelection()
                }
            }

            if context.presentation == .pane {
                PreviewStatusBar {
                    let isTSV = source.url.pathExtension.lowercased() == "tsv"
                    Text(isTSV ? "TSV" : "CSV")
                    Text("·")
                    Text("\(state.table.rows.count)\(state.table.truncated ? "+" : "") rows, \(state.table.headers.count) columns")
                    Spacer()
                }
            }
        }
        .onChange(of: source) { _, newSource in state.load(newSource, presentation: context.presentation) }
    }
}

// MARK: - 5. PDF Renderer (PDFKit)

struct PDFPreviewRenderer: FilePreviewRenderer {
    let id = "pre.pdf"
    let displayName = "PDF"
    let priority = 100

    func canPreview(url: URL, contentType: UTType?, presentation: FilePreviewPresentation) -> Bool {
        FilePreviewCatalog.builtIn.descriptor(for: url, contentType: contentType)?.id == "pdf"
    }

    var defaultZoom: PreviewZoom? { .fit }

    @MainActor
    func makeView(source: FilePreviewSource, context: FilePreviewContext) -> AnyView {
        AnyView(PDFPreviewView(source: source, context: context, zooms: context.window.previewZooms))
    }
}

private struct PDFPreviewView: View {
    let source: FilePreviewSource
    let context: FilePreviewContext
    @ObservedObject var zooms: PreviewZoomStore

    fileprivate final class StateModel: ObservableObject {
        @Published var pageCount: Int = 0
        @Published var currentPage: Int = 1
    }

    @StateObject private var state = StateModel()
    @StateObject private var findController = PDFFindController()

    var body: some View {
        let content = PDFPreviewContent(
            source: source,
            context: context,
            zooms: zooms,
            state: state,
            findController: findController,
            findState: findController.findState
        )
        if context.presentation == .pane, let entryID = context.entryID {
            content.registerPaneFind(findController, entryID: entryID, in: context.window)
        } else {
            content
        }
    }
}

private struct PDFPreviewContent: View {
    let source: FilePreviewSource
    let context: FilePreviewContext
    @ObservedObject var zooms: PreviewZoomStore
    @ObservedObject var state: PDFPreviewView.StateModel
    let findController: PDFFindController
    @ObservedObject var findState: EditorFindState

    var body: some View {
        VStack(spacing: 0) {
            if context.presentation == .pane, findState.isPresented {
                EditorFindBar(buffer: findController, state: findState, title: "Find in PDF")
                Divider()
            }
            if context.deferNativeView {
                Color.clear
            } else {
                PDFKitRepresentable(
                    url: source.url,
                    revision: source.revision,
                    compact: context.presentation == .explorer,
                    zoom: context.presentation == .pane ? zooms.zoom(for: source.url, default: .fit) : .fit,
                    findController: context.presentation == .pane ? findController : nil,
                    onPageInfo: { current, total in
                        if state.currentPage != current { state.currentPage = current }
                        if state.pageCount != total { state.pageCount = total }
                    },
                    onScaleChanged: { view in
                        guard context.presentation == .pane else { return }
                        if view.autoScales {
                            zooms.setFitScale(view.scaleFactor, for: source.url)
                        } else {
                            // Pinch zoom: keep the stored zoom in step with what's on screen.
                            zooms.set(.scale(view.scaleFactor), for: source.url, default: .fit)
                        }
                    }
                )
            }
            if context.presentation == .pane {
                PreviewStatusBar {
                    if state.pageCount > 0 {
                        Text("Page \(state.currentPage) of \(state.pageCount)")
                            .monospacedDigit()
                    } else {
                        Text("PDF")
                    }
                    if let bytes = fileByteSize(source.url) {
                        Text("·")
                        Text(formatByteSize(bytes))
                    }
                    Spacer()
                    PreviewZoomControls(store: zooms, url: source.url, initial: .fit)
                    Button("Open in Default App") {
                        NSWorkspace.shared.open(source.url)
                    }
                    .buttonStyle(.link)
                }
            }
        }
        .onAppear {
            findController.findDisplayName = source.url.lastPathComponent
        }
    }
}

private struct PDFKitRepresentable: NSViewRepresentable {
    let url: URL
    let revision: Int
    let compact: Bool
    let zoom: PreviewZoom
    var findController: PDFFindController? = nil
    let onPageInfo: (Int, Int) -> Void
    let onScaleChanged: (PDFView) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPageInfo: onPageInfo, onScaleChanged: onScaleChanged) }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.displaysPageBreaks = !compact
        view.backgroundColor = .clear
        context.coordinator.observe(view)
        findController?.attach(pdfView: view)
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        context.coordinator.onPageInfo = onPageInfo
        context.coordinator.onScaleChanged = onScaleChanged
        if findController?.pdfView !== view {
            findController?.attach(pdfView: view)
        }
        let key = "\(url.path)|\(revision)"
        if context.coordinator.loadedKey != key {
            context.coordinator.loadedKey = key
            let scale = view.autoScales ? nil : view.scaleFactor
            view.document = PDFDocument(url: url)
            // A reload (the file changed on disk) keeps a fixed zoom.
            if let scale { view.scaleFactor = scale } else { view.autoScales = true }
            context.coordinator.reportPage(view)
            findController?.documentDidReload()
        }
        switch zoom {
        case .fit:
            if !view.autoScales { view.autoScales = true }
        case .scale(let scale):
            if view.autoScales { view.autoScales = false }
            if abs(view.scaleFactor - scale) > 0.0001 { view.scaleFactor = scale }
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var loadedKey: String = ""
        var onPageInfo: (Int, Int) -> Void
        var onScaleChanged: (PDFView) -> Void
        private var observers: [NSObjectProtocol] = []

        init(onPageInfo: @escaping (Int, Int) -> Void, onScaleChanged: @escaping (PDFView) -> Void) {
            self.onPageInfo = onPageInfo
            self.onScaleChanged = onScaleChanged
        }

        isolated deinit {
            observers.forEach(NotificationCenter.default.removeObserver)
        }

        func observe(_ pdfView: PDFView) {
            observers.append(NotificationCenter.default.addObserver(
                forName: .PDFViewPageChanged,
                object: pdfView,
                queue: .main
            ) { [weak self, weak pdfView] _ in
                Task { @MainActor [weak self, weak pdfView] in
                    guard let self, let pdfView else { return }
                    self.reportPage(pdfView)
                }
            })
            // Reported after the update that caused it, so the store never changes mid-render.
            observers.append(NotificationCenter.default.addObserver(
                forName: .PDFViewScaleChanged,
                object: pdfView,
                queue: .main
            ) { [weak self, weak pdfView] _ in
                Task { @MainActor [weak self, weak pdfView] in
                    guard let self, let pdfView else { return }
                    self.onScaleChanged(pdfView)
                }
            })
        }

        func reportPage(_ pdfView: PDFView) {
            guard let doc = pdfView.document else {
                onPageInfo(0, 0)
                return
            }
            let total = doc.pageCount
            let current: Int
            if let page = pdfView.currentPage {
                current = doc.index(for: page) + 1
            } else {
                current = total > 0 ? 1 : 0
            }
            onPageInfo(current, total)
        }
    }
}

// MARK: - 6. Native Image Renderer

struct ImagePreviewRenderer: FilePreviewRenderer {
    let id = "pre.image"
    let displayName = "Image"
    let priority = 80

    func canPreview(url: URL, contentType: UTType?, presentation: FilePreviewPresentation) -> Bool {
        FilePreviewCatalog.builtIn.descriptor(for: url, contentType: contentType)?.id == "image"
    }

    var defaultZoom: PreviewZoom? { .fit }

    @MainActor
    func makeView(source: FilePreviewSource, context: FilePreviewContext) -> AnyView {
        AnyView(ImagePreviewView(source: source, context: context, zooms: context.window.previewZooms))
    }
}

private final class CachedPreviewImage: NSObject {
    let image: NSImage
    let pixelSize: CGSize?
    let byteSize: Int64?

    init(image: NSImage, pixelSize: CGSize?, byteSize: Int64?) {
        self.image = image
        self.pixelSize = pixelSize
        self.byteSize = byteSize
    }
}

@MainActor
private enum ImagePreviewCache {
    static let shared: NSCache<NSString, CachedPreviewImage> = {
        let cache = NSCache<NSString, CachedPreviewImage>()
        cache.countLimit = 24
        return cache
    }()

    static func cacheKey(for source: FilePreviewSource) -> String {
        let mod = (try? source.url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0
        return "\(source.url.path)|\(mod)"
    }
}

private struct ImagePreviewView: View {
    let source: FilePreviewSource
    let context: FilePreviewContext
    @ObservedObject var zooms: PreviewZoomStore

    private final class StateModel: ObservableObject {
        @Published var image: NSImage?
        @Published var pixelSize: CGSize?
        @Published var byteSize: Int64?
        @Published var failed = false
        @Published var showCheckerboard = true
        /// Size of the preview area, used to work out the scale Fit shows.
        var viewportSize: CGSize = .zero
        var loadTask: Task<Void, Never>?
        var loadedKey: String = ""

        @MainActor
        init(source: FilePreviewSource) {
            let key = ImagePreviewCache.cacheKey(for: source)
            if let cached = ImagePreviewCache.shared.object(forKey: key as NSString) {
                self.image = cached.image
                self.pixelSize = cached.pixelSize
                self.byteSize = cached.byteSize
                self.loadedKey = key
            }
        }

        /// The scale Fit shows: the image inside the area less its 20 pt padding on each side.
        var fitScale: Double? {
            guard let image else { return nil }
            let base = pixelSize ?? image.size
            let padding: CGFloat = 40
            guard base.width > 0, base.height > 0,
                  viewportSize.width > padding, viewportSize.height > padding else { return nil }
            return min((viewportSize.width - padding) / base.width,
                       (viewportSize.height - padding) / base.height)
        }

        deinit { loadTask?.cancel() }
    }

    @StateObject private var state: StateModel

    init(source: FilePreviewSource, context: FilePreviewContext, zooms: PreviewZoomStore) {
        self.source = source
        self.context = context
        self.zooms = zooms
        _state = StateObject(wrappedValue: StateModel(source: source))
    }

    private var zoom: PreviewZoom {
        context.presentation == .pane ? zooms.zoom(for: source.url, default: .fit) : .fit
    }

    private func reportFitScale() {
        guard context.presentation == .pane else { return }
        zooms.setFitScale(state.fitScale, for: source.url)
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if state.showCheckerboard {
                    TransparencyCheckerboard()
                }
                if let image = state.image {
                    if case .scale(let scale) = zoom {
                        let baseSize = state.pixelSize ?? image.size
                        // Centered while smaller than the pane; scrolls once larger.
                        GeometryReader { geometry in
                            ScrollView([.horizontal, .vertical]) {
                                Image(nsImage: image)
                                    .resizable()
                                    .frame(width: max(1, baseSize.width * scale),
                                           height: max(1, baseSize.height * scale))
                                    .padding(20)
                                    .frame(minWidth: geometry.size.width, minHeight: geometry.size.height)
                            }
                        }
                    } else {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .padding(context.presentation == .explorer ? 10 : 20)
                    }
                } else if state.failed {
                    ContentUnavailableView("Can't Load Image", systemImage: "photo")
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: CGSize.self) { $0.size } action: {
                state.viewportSize = $0
                reportFitScale()
            }

            if context.presentation == .pane {
                PreviewStatusBar {
                    if let px = state.pixelSize {
                        Text("\(Int(px.width)) × \(Int(px.height))")
                            .monospacedDigit()
                    }
                    let ext = source.url.pathExtension.uppercased()
                    if !ext.isEmpty {
                        Text("·")
                        Text(ext)
                    }
                    if let bytes = state.byteSize {
                        Text("·")
                        Text(formatByteSize(bytes))
                    }
                    Spacer()
                    Button {
                        state.showCheckerboard.toggle()
                    } label: {
                        Image(systemName: state.showCheckerboard ? "checkerboard.rectangle" : "square")
                    }
                    .buttonStyle(FlatToolbarButtonStyle(isSelected: state.showCheckerboard))
                    .help("Toggle Transparency Grid")
                    .accessibilityLabel("Toggle Transparency Grid")

                    PreviewZoomControls(store: zooms, url: source.url, initial: .fit)
                    Button("Open in Default App") {
                        NSWorkspace.shared.open(source.url)
                    }
                    .buttonStyle(.link)
                }
            }
        }
        .onAppear { loadImage() }
        .onChange(of: source) { _, _ in loadImage() }
    }

    private func loadImage() {
        let key = ImagePreviewCache.cacheKey(for: source)
        guard state.loadedKey != key else { return }
        state.loadedKey = key
        state.loadTask?.cancel()
        if let cached = ImagePreviewCache.shared.object(forKey: key as NSString) {
            state.image = cached.image
            state.pixelSize = cached.pixelSize
            state.byteSize = cached.byteSize
            state.failed = false
            reportFitScale()
            return
        }
        let url = source.url
        state.loadTask = Task.detached(priority: .userInitiated) {
            let nsImage = NSImage(contentsOf: url)
            let rep = nsImage?.representations.first
            let px: CGSize?
            if let rep, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
                px = CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
            } else {
                px = nsImage?.size
            }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
            await MainActor.run {
                guard !Task.isCancelled else { return }
                if let nsImage {
                    ImagePreviewCache.shared.setObject(
                        CachedPreviewImage(image: nsImage, pixelSize: px, byteSize: size),
                        forKey: key as NSString
                    )
                }
                state.image = nsImage
                state.pixelSize = px
                state.byteSize = size
                state.failed = (nsImage == nil)
                reportFitScale()
            }
        }
    }
}

// MARK: - 7. Explorer Text / Code Snippet Renderer

struct ExplorerCodePreviewRenderer: FilePreviewRenderer {
    let id = "pre.explorer-text"
    let displayName = "Text"
    let priority = 20

    func canPreview(url: URL, contentType: UTType?, presentation: FilePreviewPresentation) -> Bool {
        guard presentation == .explorer else { return false }
        // Only handle ordinary text/source files in File Explorer; binary/external formats go to Quick Look.
        if FilePreviewCatalog.builtIn.isBinaryPreviewFile(url, contentType: contentType) {
            return false
        }
        if let contentType, contentType.conforms(to: .text) || contentType.conforms(to: .sourceCode)
            || contentType.conforms(to: .json) || contentType.conforms(to: .xml) || contentType.conforms(to: .yaml) {
            return true
        }
        // Check a tiny prefix for UTF-8 text without NUL bytes.
        guard let handle = try? FileHandle(forReadingFrom: url),
              let sample = try? handle.read(upToCount: 512) else { return false }
        try? handle.close()
        if sample.isEmpty { return true }
        return !sample.contains(0) && String(data: sample, encoding: .utf8) != nil
    }

    @MainActor
    func makeView(source: FilePreviewSource, context: FilePreviewContext) -> AnyView {
        AnyView(ExplorerCodePreviewView(source: source))
    }
}

private struct ExplorerCodePreviewView: View {
    let source: FilePreviewSource

    private final class StateModel: ObservableObject {
        @Published var text: String = ""
        @Published var truncated = false
        var loadedKey: String = ""
        var loadTask: Task<Void, Never>?

        deinit { loadTask?.cancel() }
    }

    @StateObject private var state = StateModel()

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: state.text)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if state.truncated {
                    Text("Preview truncated — open file to view all.")
                        .font(.caption2)
                        .foregroundStyle(.paneSecondary)
                }
            }
            .padding(10)
        }
        .onAppear { load() }
        .onChange(of: source) { _, _ in load() }
    }

    private func load() {
        let key = "\(source.url.path)|\(source.revision)"
        guard state.loadedKey != key else { return }
        state.loadedKey = key
        state.loadTask?.cancel()
        if let live = source.liveText {
            let maxChars = 16_000
            if live.count > maxChars {
                state.text = String(live.prefix(maxChars))
                state.truncated = true
            } else {
                state.text = live
                state.truncated = false
            }
            return
        }
        let url = source.url
        state.loadTask = Task.detached(priority: .userInitiated) {
            let maxBytes = 32_768
            let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            let loaded = loadDiskText(url, maxBytes: maxBytes) ?? ""
            await MainActor.run {
                guard !Task.isCancelled else { return }
                state.text = loaded
                state.truncated = fileSize > maxBytes
            }
        }
    }
}

// MARK: - 8. System Quick Look Universal Fallback (Third-Party & External Formats)

struct QuickLookPreviewRenderer: FilePreviewRenderer {
    let id = "pre.quicklook"
    let displayName = "Quick Look"
    let priority = 0

    func canPreview(url: URL, contentType: UTType?, presentation: FilePreviewPresentation) -> Bool {
        true
    }

    @MainActor
    func makeView(source: FilePreviewSource, context: FilePreviewContext) -> AnyView {
        AnyView(QuickLookPreviewHostView(source: source, context: context))
    }
}

private struct QuickLookPreviewHostView: View {
    let source: FilePreviewSource
    let context: FilePreviewContext

    var body: some View {
        VStack(spacing: 0) {
            if context.deferNativeView {
                Color.clear
            } else {
                QLPreviewViewRepresentable(
                    url: source.url,
                    revision: source.revision,
                    style: context.presentation == .explorer ? .compact : .normal
                )
            }
            if context.presentation == .pane {
                PreviewStatusBar {
                    Text(source.contentType?.localizedDescription ?? "Quick Look")
                    if let bytes = fileByteSize(source.url) {
                        Text("·")
                        Text(formatByteSize(bytes))
                    }
                    Spacer()
                    Button("Open in Default App") {
                        NSWorkspace.shared.open(source.url)
                    }
                    .buttonStyle(.link)
                }
            }
        }
    }
}

private struct QLPreviewViewRepresentable: NSViewRepresentable {
    let url: URL
    let revision: Int
    let style: QLPreviewViewStyle

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: style) ?? QLPreviewView()
        view.autostarts = true
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        let key = "\(url.path)|\(revision)"
        guard context.coordinator.loadedKey != key else { return }
        context.coordinator.loadedKey = key
        view.previewItem = url as NSURL
        view.refreshPreviewItem()
    }

    static func dismantleNSView(_ view: QLPreviewView, coordinator: Coordinator) {
        view.close()
    }

    final class Coordinator {
        var loadedKey: String = ""
    }
}
