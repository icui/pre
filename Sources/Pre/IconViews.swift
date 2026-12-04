import AppKit
import EditorCore
import SwiftUI

private struct IconPackKey: EnvironmentKey {
    static let defaultValue: any IconPack = BuiltInIconPack.shared
}

extension EnvironmentValues {
    /// Active icon pack for file types and chat providers. Defaults to `BuiltInIconPack.shared`;
    /// a future Settings › Icon Pack option can override this at the window or app root.
    var iconPack: any IconPack {
        get { self[IconPackKey.self] }
        set { self[IconPackKey.self] = newValue }
    }
}

/// Renders a monochrome smart-entry icon through the active `IconPack`, preserving `.fill`
/// styling for entries currently open in a pane.
struct EntryIconView: View {
    @Environment(\.iconPack) private var iconPack
    let entry: SmartEntry?
    var isInPane: Bool = false
    var size: CGFloat = 17
    /// Fallback SF Symbol for an untitled or unrecognized file (`doc.text` in sidebar, `doc` in explorer).
    var fallbackFileSymbol: String = "doc.text"

    var body: some View {
        IconGlyphView(glyph: resolvedGlyph, isFilled: isInPane, size: size)
    }

    private var resolvedGlyph: IconGlyph {
        guard let entry else { return .sfSymbol("rectangle") }
        switch entry.kind {
        case .file:
            if let fileName = entry.fileIconName {
                let glyph = iconPack.fileIcon(forFileName: fileName)
                if glyph == .sfSymbol("doc") { return .sfSymbol(fallbackFileSymbol) }
                return glyph
            }
            return .sfSymbol(fallbackFileSymbol)
        case .chat:
            if let provider = entry.chatProvider {
                return iconPack.chatProviderIcon(for: provider)
            }
            return .sfSymbol(entry.kind.symbolName)
        default:
            return .sfSymbol(entry.kind.symbolName)
        }
    }
}

/// Renders a monochrome file or folder icon for a filename/path through the active `IconPack`.
struct FileTypeIconView: View {
    @Environment(\.iconPack) private var iconPack
    let fileName: String
    var isDirectory: Bool = false
    var isFilled: Bool = false
    var size: CGFloat = 14
    var fallbackFileSymbol: String = "doc"

    var body: some View {
        if isDirectory {
            Image(systemName: "folder")
                .symbolVariant(isFilled ? .fill : .none)
                .font(.system(size: size))
        } else {
            let glyph = iconPack.fileIcon(forFileName: fileName)
            let resolved = glyph == .sfSymbol("doc") ? IconGlyph.sfSymbol(fallbackFileSymbol) : glyph
            IconGlyphView(glyph: resolved, isFilled: isFilled, size: size)
        }
    }
}

/// Renders any `IconGlyph` (system SF Symbol, built-in monochrome vector, or future user pack asset).
struct IconGlyphView: View {
    let glyph: IconGlyph
    var isFilled: Bool = false
    var size: CGFloat = 17

    var body: some View {
        switch glyph {
        case .sfSymbol(let name):
            Image(systemName: name)
                .symbolVariant(isFilled ? .fill : .none)
                .contentTransition(.identity)
                .font(.system(size: size))
        case .vector(let icon):
            BuiltInVectorIconView(icon: icon, isFilled: isFilled, size: size)
        case .asset(let url, let isTemplate):
            if let nsImage = NSImage(contentsOf: url) {
                let _ = (nsImage.isTemplate = isTemplate)
                Image(nsImage: nsImage)
                    .renderingMode(isTemplate ? .template : .original)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size, height: size)
            } else {
                Image(systemName: "doc")
                    .symbolVariant(isFilled ? .fill : .none)
                    .font(.system(size: size))
            }
        }
    }
}

// MARK: - Built-in Zed-style monochrome vector glyphs

/// Renders `BuiltInVectorIcon` on a normalized 16×16 grid scaled to `size`, adopting the current
/// SwiftUI foreground style (neutral gray in sidebar/panes, white on emphasized selection).
struct BuiltInVectorIconView: View {
    let icon: BuiltInVectorIcon
    let isFilled: Bool
    let size: CGFloat

    var body: some View {
        switch icon {
        case .claude:
            ClaudeStarburstShape()
                .stroke(.foreground, style: StrokeStyle(lineWidth: size * (isFilled ? 0.135 : 0.105),
                                                        lineCap: .round, lineJoin: .round))
                .frame(width: size, height: size)
        case .codex:
            CodexKnotShape()
                .stroke(.foreground, style: StrokeStyle(lineWidth: size * (isFilled ? 0.105 : 0.075),
                                                        lineCap: .round, lineJoin: .round))
                .frame(width: size, height: size)
        case .antigravity:
            AntigravityMarkView(isFilled: isFilled, size: size)
        case .markdown:
            MarkdownBadgeView(isFilled: isFilled, size: size)
        case .javascript:
            SquareMonogramBadgeView(text: "JS", isFilled: isFilled, size: size)
        case .typescript:
            SquareMonogramBadgeView(text: "TS", isFilled: isFilled, size: size)
        case .react:
            ReactAtomView(isFilled: isFilled, size: size)
        case .python:
            PythonMarkView(isFilled: isFilled, size: size)
        case .rust:
            RustGearView(isFilled: isFilled, size: size)
        case .go:
            GoWordmarkView(isFilled: isFilled, size: size)
        case .cLang:
            HexagonMonogramView(text: "C", isFilled: isFilled, size: size)
        case .cppLang:
            HexagonMonogramView(text: "C+", isFilled: isFilled, size: size)
        case .headerLang:
            HexagonMonogramView(text: "H", isFilled: isFilled, size: size)
        case .csharpLang:
            HexagonMonogramView(text: "C#", isFilled: isFilled, size: size)
        }
    }
}

/// Claude Code's monochrome starburst (8 bold rounded-cap rays radiating from a compact hub).
private struct ClaudeStarburstShape: Shape {
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let r = min(rect.width, rect.height) * 0.44
        let rays = 8

        var path = Path()
        for i in 0..<rays {
            let angle = CGFloat(i) * (.pi * 2 / CGFloat(rays)) - .pi / 2 + 0.18
            let outerR = i.isMultiple(of: 2) ? r : r * 0.86
            path.move(to: center)
            path.addLine(to: CGPoint(x: center.x + cos(angle) * outerR,
                                     y: center.y + sin(angle) * outerR))
        }
        return path
    }
}

/// Codex / OpenAI's monochrome 6-petal interwoven knot.
private struct CodexKnotShape: Shape {
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let r = min(rect.width, rect.height) * 0.43
        let loopRadius = r * 0.56
        let offset = r * 0.44

        var path = Path()
        for i in 0..<6 {
            let angle = CGFloat(i) * (.pi / 3) - .pi / 6
            let cx = center.x + cos(angle) * offset
            let cy = center.y + sin(angle) * offset
            let start = angle - .pi * 0.52
            let end = angle + .pi * 0.62
            path.move(to: CGPoint(x: cx + cos(start) * loopRadius,
                                  y: cy + sin(start) * loopRadius))
            path.addArc(center: CGPoint(x: cx, y: cy), radius: loopRadius,
                        startAngle: .radians(Double(start)),
                        endAngle: .radians(Double(end)), clockwise: false)
        }
        return path
    }
}

/// Antigravity's monochrome ascending delta-arch with a lifted apex dot.
private struct AntigravityMarkView: View {
    let isFilled: Bool
    let size: CGFloat

    var body: some View {
        let s = size / 16
        ZStack {
            Path { p in
                p.move(to: CGPoint(x: 3.0 * s, y: 13.0 * s))
                p.addQuadCurve(to: CGPoint(x: 8.0 * s, y: 3.4 * s),
                               control: CGPoint(x: 5.2 * s, y: 6.2 * s))
                p.addQuadCurve(to: CGPoint(x: 13.0 * s, y: 13.0 * s),
                               control: CGPoint(x: 10.8 * s, y: 6.2 * s))
                if isFilled {
                    p.addLine(to: CGPoint(x: 10.5 * s, y: 13.0 * s))
                    p.addQuadCurve(to: CGPoint(x: 8.0 * s, y: 7.4 * s),
                                   control: CGPoint(x: 9.2 * s, y: 9.2 * s))
                    p.addQuadCurve(to: CGPoint(x: 5.5 * s, y: 13.0 * s),
                                   control: CGPoint(x: 6.8 * s, y: 9.2 * s))
                    p.closeSubpath()
                }
            }
            .modifier(FillOrStroke(isFilled: isFilled, lineWidth: size * 0.115))

            Circle()
                .fill(.foreground)
                .frame(width: size * 0.18, height: size * 0.18)
                .offset(y: size * 0.14)
        }
        .frame(width: size, height: size)
    }
}

/// Zed-style monochrome Markdown `M↓` badge.
private struct MarkdownBadgeView: View {
    let isFilled: Bool
    let size: CGFloat

    var body: some View {
        let s = size / 16
        let badge = ZStack {
            RoundedRectangle(cornerRadius: 2.2 * s)
                .modifier(FillOrStroke(isFilled: isFilled, lineWidth: 1.25 * s))
                .frame(width: 14.2 * s, height: 10.2 * s)

            Path { p in
                // M
                p.move(to: CGPoint(x: 3.3 * s, y: 10.6 * s))
                p.addLine(to: CGPoint(x: 3.3 * s, y: 5.4 * s))
                p.addLine(to: CGPoint(x: 5.5 * s, y: 8.2 * s))
                p.addLine(to: CGPoint(x: 7.7 * s, y: 5.4 * s))
                p.addLine(to: CGPoint(x: 7.7 * s, y: 10.6 * s))
                // Down arrow
                p.move(to: CGPoint(x: 11.4 * s, y: 5.3 * s))
                p.addLine(to: CGPoint(x: 11.4 * s, y: 10.4 * s))
                p.move(to: CGPoint(x: 9.7 * s, y: 8.7 * s))
                p.addLine(to: CGPoint(x: 11.4 * s, y: 10.5 * s))
                p.addLine(to: CGPoint(x: 13.1 * s, y: 8.7 * s))
            }
            .stroke(.foreground, style: StrokeStyle(lineWidth: 1.3 * s, lineCap: .round, lineJoin: .round))
            .blendMode(isFilled ? .destinationOut : .normal)
        }
        .frame(width: size, height: size)

        if isFilled {
            badge.compositingGroup()
        } else {
            badge
        }
    }
}

/// Zed-style rounded-square emblem for JavaScript (`JS`) and TypeScript (`TS`).
private struct SquareMonogramBadgeView: View {
    let text: String
    let isFilled: Bool
    let size: CGFloat

    var body: some View {
        let s = size / 16
        let badge = ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: 2.6 * s)
                .modifier(FillOrStroke(isFilled: isFilled, lineWidth: 1.25 * s))
                .frame(width: 13.4 * s, height: 13.4 * s)

            Text(text)
                .font(.system(size: size * 0.44, weight: .heavy))
                .fontWidth(.condensed)
                .tracking(-0.3)
                .lineLimit(1)
                .padding(.trailing, 2.2 * s)
                .padding(.bottom, 1.4 * s)
                .blendMode(isFilled ? .destinationOut : .normal)
        }
        .frame(width: size, height: size)

        if isFilled {
            badge.compositingGroup()
        } else {
            badge
        }
    }
}

/// Monochrome React atom (3 tilted orbits + center nucleus).
private struct ReactAtomView: View {
    let isFilled: Bool
    let size: CGFloat

    var body: some View {
        let stroke = size * (isFilled ? 0.085 : 0.065)
        ZStack {
            ForEach(0..<3, id: \.self) { index in
                Ellipse()
                    .stroke(.foreground, lineWidth: stroke)
                    .frame(width: size * 0.90, height: size * 0.36)
                    .rotationEffect(.degrees(Double(index) * 60))
            }
            Circle()
                .fill(.foreground)
                .frame(width: size * (isFilled ? 0.22 : 0.16), height: size * (isFilled ? 0.22 : 0.16))
        }
        .frame(width: size, height: size)
    }
}

/// Minimal monochrome Python interlocking twin-block silhouette.
private struct PythonMarkView: View {
    let isFilled: Bool
    let size: CGFloat

    var body: some View {
        let s = size / 16
        let mark = ZStack {
            // Top-left snake block
            RoundedRectangle(cornerRadius: 2.4 * s)
                .modifier(FillOrStroke(isFilled: isFilled, lineWidth: 1.2 * s))
                .frame(width: 7.4 * s, height: 6.2 * s)
                .offset(x: -1.6 * s, y: -2.8 * s)
            // Bottom-right snake block
            RoundedRectangle(cornerRadius: 2.4 * s)
                .modifier(FillOrStroke(isFilled: isFilled, lineWidth: 1.2 * s))
                .frame(width: 7.4 * s, height: 6.2 * s)
                .offset(x: 1.6 * s, y: 2.8 * s)

            // Eyes
            Circle()
                .fill(.foreground)
                .frame(width: 1.6 * s, height: 1.6 * s)
                .offset(x: -2.8 * s, y: -3.8 * s)
                .blendMode(isFilled ? .destinationOut : .normal)
            Circle()
                .fill(.foreground)
                .frame(width: 1.6 * s, height: 1.6 * s)
                .offset(x: 2.8 * s, y: 3.8 * s)
                .blendMode(isFilled ? .destinationOut : .normal)
        }
        .frame(width: size, height: size)

        if isFilled {
            mark.compositingGroup()
        } else {
            mark
        }
    }
}

/// Minimal monochrome Rust gear ring with `R`.
private struct RustGearView: View {
    let isFilled: Bool
    let size: CGFloat

    var body: some View {
        let s = size / 16
        let content = ZStack {
            Circle()
                .modifier(FillOrStroke(isFilled: isFilled, lineWidth: 1.3 * s))
                .frame(width: 11.4 * s, height: 11.4 * s)
            ForEach(0..<8, id: \.self) { i in
                RoundedRectangle(cornerRadius: 0.6 * s)
                    .fill(.foreground)
                    .frame(width: 1.8 * s, height: 2.4 * s)
                    .offset(y: -6.4 * s)
                    .rotationEffect(.degrees(Double(i) * 45))
            }
            Text("R")
                .font(.system(size: size * 0.44, weight: .heavy))
                .blendMode(isFilled ? .destinationOut : .normal)
        }
        .frame(width: size, height: size)

        if isFilled {
            content.compositingGroup()
        } else {
            content
        }
    }
}

/// Minimal monochrome Go slanted wordmark.
private struct GoWordmarkView: View {
    let isFilled: Bool
    let size: CGFloat

    var body: some View {
        Text("GO")
            .font(.system(size: size * (isFilled ? 0.56 : 0.52), weight: isFilled ? .black : .heavy))
            .fontWidth(.condensed)
            .italic()
            .tracking(-0.4)
            .frame(width: size, height: size)
    }
}

/// Monochrome hexagon emblem for C / C++ / Header / C#.
private struct HexagonMonogramView: View {
    let text: String
    let isFilled: Bool
    let size: CGFloat

    var body: some View {
        let s = size / 16
        let badge = ZStack {
            HexagonShape()
                .modifier(FillOrStroke(isFilled: isFilled, lineWidth: 1.25 * s))
                .frame(width: 13.4 * s, height: 14.4 * s)
            Text(text)
                .font(.system(size: size * (text.count == 1 ? 0.46 : 0.37), weight: .heavy))
                .fontWidth(.condensed)
                .tracking(-0.3)
                .lineLimit(1)
                .blendMode(isFilled ? .destinationOut : .normal)
        }
        .frame(width: size, height: size)

        if isFilled {
            badge.compositingGroup()
        } else {
            badge
        }
    }
}

private struct HexagonShape: Shape {
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let rx = rect.width * 0.5
        let ry = rect.height * 0.5
        var path = Path()
        for i in 0..<6 {
            let angle = CGFloat(i) * (.pi / 3) - .pi / 2
            let pt = CGPoint(x: center.x + cos(angle) * rx, y: center.y + sin(angle) * ry)
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        path.closeSubpath()
        return path
    }
}

private struct FillOrStroke: ViewModifier {
    let isFilled: Bool
    let lineWidth: CGFloat

    func body(content: Content) -> some View {
        content
    }
}

private extension Shape {
    @ViewBuilder
    func modifier(_ style: FillOrStroke) -> some View {
        if style.isFilled {
            self.fill(.foreground)
        } else {
            self.stroke(.foreground, lineWidth: style.lineWidth)
        }
    }
}

// MARK: - AppKit template NSImage renderer (for NSMenuItem)

@MainActor
enum IconPackRenderer {
    static func menuImage(for entry: SmartEntry, canonical: URL? = nil,
                          pack: any IconPack = BuiltInIconPack.shared,
                          pointSize: CGFloat = 14) -> NSImage? {
        if let canonical, canonical.path == "/" {
            return symbolImage("internaldrive", pointSize: pointSize)
        }
        let glyph: IconGlyph
        switch entry.kind {
        case .file:
            if let name = entry.fileIconName {
                let resolved = pack.fileIcon(forFileName: name)
                glyph = resolved == .sfSymbol("doc") ? .sfSymbol(entry.kind.symbolName) : resolved
            } else {
                glyph = .sfSymbol(entry.kind.symbolName)
            }
        case .chat:
            glyph = entry.chatProvider.map { pack.chatProviderIcon(for: $0) } ?? .sfSymbol(entry.kind.symbolName)
        default:
            glyph = .sfSymbol(entry.kind.symbolName)
        }
        return image(for: glyph, pointSize: pointSize)
    }

    static func image(for glyph: IconGlyph, pointSize: CGFloat = 14) -> NSImage? {
        switch glyph {
        case .sfSymbol(let name):
            return symbolImage(name, pointSize: pointSize)
        case .vector(let icon):
            let view = BuiltInVectorIconView(icon: icon, isFilled: false, size: pointSize)
                .foregroundStyle(.black)
                .frame(width: pointSize, height: pointSize)
            let renderer = ImageRenderer(content: view)
            renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
            guard let cg = renderer.cgImage else { return nil }
            let image = NSImage(cgImage: cg, size: NSSize(width: pointSize, height: pointSize))
            image.isTemplate = true
            return image
        case .asset(let url, let isTemplate):
            guard let image = NSImage(contentsOf: url) else { return nil }
            image.size = NSSize(width: pointSize, height: pointSize)
            image.isTemplate = isTemplate
            return image
        }
    }

    private static func symbolImage(_ name: String, pointSize: CGFloat) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        image?.isTemplate = true
        return image
    }
}
