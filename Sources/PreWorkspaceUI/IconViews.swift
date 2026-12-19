import EditorCore
import SwiftUI
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

private struct IconPackKey: EnvironmentKey {
    static let defaultValue: any IconPack = BuiltInIconPack.shared
}

extension EnvironmentValues {
    /// Active icon pack for file types and chat providers. Defaults to `BuiltInIconPack.shared`;
    /// a future Settings › Icon Pack option can override this at the window or app root.
    public var iconPack: any IconPack {
        get { self[IconPackKey.self] }
        set { self[IconPackKey.self] = newValue }
    }
}

/// Renders a monochrome smart-entry icon through the active `IconPack`, preserving `.fill`
/// styling for entries currently open in a pane.
public struct EntryIconView: View {
    @Environment(\.iconPack) private var iconPack
    let entry: SmartEntry?
    var isInPane: Bool = false
    var size: CGFloat = 17
    /// Fallback SF Symbol for an untitled or unrecognized file (`doc.text` in sidebar, `doc` in explorer).
    var fallbackFileSymbol: String = "doc.text"

    public init(entry: SmartEntry?, isInPane: Bool = false, size: CGFloat = 17, fallbackFileSymbol: String = "doc.text") {
        self.entry = entry
        self.isInPane = isInPane
        self.size = size
        self.fallbackFileSymbol = fallbackFileSymbol
    }

    public var body: some View {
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
public struct FileTypeIconView: View {
    @Environment(\.iconPack) private var iconPack
    let fileName: String
    var isDirectory: Bool = false
    var isFilled: Bool = false
    var size: CGFloat = 14
    var fallbackFileSymbol: String = "doc"

    public init(fileName: String, isDirectory: Bool = false, isFilled: Bool = false, size: CGFloat = 14,
                fallbackFileSymbol: String = "doc") {
        self.fileName = fileName
        self.isDirectory = isDirectory
        self.isFilled = isFilled
        self.size = size
        self.fallbackFileSymbol = fallbackFileSymbol
    }

    public var body: some View {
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

/// Renders any `IconGlyph` (system SF Symbol, corner-badged base symbol, built-in monochrome
/// vector, or future user pack asset).
public struct IconGlyphView: View {
    let glyph: IconGlyph
    var isFilled: Bool = false
    var size: CGFloat = 17

    public init(glyph: IconGlyph, isFilled: Bool = false, size: CGFloat = 17) {
        self.glyph = glyph
        self.isFilled = isFilled
        self.size = size
    }

    public var body: some View {
        switch glyph {
        case .sfSymbol(let name):
            Image(systemName: name)
                .symbolVariant(isFilled ? .fill : .none)
                .contentTransition(.identity)
                .font(.system(size: size))
        case .vector(let icon):
            BuiltInVectorIconView(icon: icon, isFilled: isFilled, size: size)
        case .badged(let base, let badge):
            BadgedSymbolIconView(baseSymbol: base, badge: badge, isFilled: isFilled, size: size)
        case .asset(let url, let isTemplate):
            if let image = Self.assetImage(url, isTemplate: isTemplate) {
                image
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

extension IconGlyphView {
    static func assetImage(_ url: URL, isTemplate: Bool) -> Image? {
        #if canImport(AppKit)
        guard let image = NSImage(contentsOf: url) else { return nil }
        image.isTemplate = isTemplate
        return Image(nsImage: image)
        #else
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        return Image(uiImage: image)
        #endif
    }
}

// MARK: - Corner-badged base symbol (macOS .badge.* style)

/// Renders the base entry SF Symbol (`doc` or `bubble.left`) with a bottom-right corner badge
/// knocked cleanly out of the base glyph via `.destinationOut`, so the badge never collides with
/// the base outline or filled interior.
private struct BadgedSymbolIconView: View {
    let baseSymbol: String
    let badge: IconBadge
    let isFilled: Bool
    let size: CGFloat

    private var badgeSize: CGFloat { size * 0.56 }
    private var badgeOffset: CGSize {
        CGSize(width: size * 0.16, height: size * 0.12)
    }

    var body: some View {
        let baseWithCutout = Image(systemName: baseSymbol)
            .symbolVariant(isFilled ? .fill : .none)
            .contentTransition(.identity)
            .font(.system(size: size))
            .overlay(alignment: .bottomTrailing) {
                cutoutHalo
                    .offset(badgeOffset)
                    .blendMode(.destinationOut)
            }
            .compositingGroup()

        baseWithCutout
            .overlay(alignment: .bottomTrailing) {
                badgeContent
                    .offset(badgeOffset)
            }
    }

    @ViewBuilder
    private var cutoutHalo: some View {
        let pad = size * 0.10
        switch badge {
        case .monogram(let text):
            let width = text.count >= 3 ? badgeSize * 1.28 : (text.count == 2 ? badgeSize * 0.96 : badgeSize * 0.62)
            RoundedRectangle(cornerRadius: size * 0.14)
                .fill(.black)
                .frame(width: width + pad, height: badgeSize * 0.58 + pad)
        case .sfSymbol, .vector:
            Circle()
                .fill(.black)
                .frame(width: badgeSize * 0.96 + pad, height: badgeSize * 0.96 + pad)
        }
    }

    @ViewBuilder
    private var badgeContent: some View {
        switch badge {
        case .sfSymbol(let name):
            Image(systemName: name)
                .font(.system(size: badgeSize * 0.88, weight: .semibold))
                .frame(width: badgeSize, height: badgeSize)
        case .vector(let icon):
            BuiltInVectorIconView(icon: icon, isFilled: true, size: badgeSize * 1.04)
        case .monogram(let text):
            Text(text)
                .font(.system(size: badgeSize * (text.count >= 3 ? 0.62 : 0.72), weight: .heavy))
                .fontWidth(.condensed)
                .tracking(text.count >= 3 ? -0.35 : -0.2)
                .lineLimit(1)
                .fixedSize()
                .frame(height: badgeSize * 0.58)
        }
    }
}

// MARK: - Built-in monochrome vector glyphs

/// Renders `BuiltInVectorIcon` on a normalized 16×16 grid scaled to `size`, adopting the current
/// SwiftUI foreground style (neutral gray in sidebar/panes, white on emphasized selection).
public struct BuiltInVectorIconView: View {
    let icon: BuiltInVectorIcon
    let isFilled: Bool
    let size: CGFloat

    public init(icon: BuiltInVectorIcon, isFilled: Bool, size: CGFloat) {
        self.icon = icon
        self.isFilled = isFilled
        self.size = size
    }

    public var body: some View {
        switch icon {
        case .claude:
            ClaudeStarburstShape()
                .stroke(.foreground, style: StrokeStyle(lineWidth: size * (isFilled ? 0.15 : 0.115),
                                                        lineCap: .round, lineJoin: .round))
                .frame(width: size, height: size)
        case .codex:
            CodexKnotShape()
                .stroke(.foreground, style: StrokeStyle(lineWidth: size * (isFilled ? 0.12 : 0.085),
                                                        lineCap: .round, lineJoin: .round))
                .frame(width: size, height: size)
        case .antigravity:
            AntigravityMarkView(isFilled: isFilled, size: size)
        case .react:
            ReactAtomView(isFilled: isFilled, size: size)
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
            let outerR = i.isMultiple(of: 2) ? r : r * 0.84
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
        let r = min(rect.width, rect.height) * 0.42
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
                p.move(to: CGPoint(x: 2.6 * s, y: 13.2 * s))
                p.addQuadCurve(to: CGPoint(x: 8.0 * s, y: 2.8 * s),
                               control: CGPoint(x: 5.0 * s, y: 6.0 * s))
                p.addQuadCurve(to: CGPoint(x: 13.4 * s, y: 13.2 * s),
                               control: CGPoint(x: 11.0 * s, y: 6.0 * s))
                if isFilled {
                    p.addLine(to: CGPoint(x: 10.6 * s, y: 13.2 * s))
                    p.addQuadCurve(to: CGPoint(x: 8.0 * s, y: 7.2 * s),
                                   control: CGPoint(x: 9.2 * s, y: 9.2 * s))
                    p.addQuadCurve(to: CGPoint(x: 5.4 * s, y: 13.2 * s),
                                   control: CGPoint(x: 6.8 * s, y: 9.2 * s))
                    p.closeSubpath()
                }
            }
            .modifier(FillOrStroke(isFilled: isFilled, lineWidth: size * 0.13))

            Circle()
                .fill(.foreground)
                .frame(width: size * 0.22, height: size * 0.22)
                .offset(y: size * 0.14)
        }
        .frame(width: size, height: size)
    }
}

/// Monochrome React atom (3 tilted orbits + center nucleus).
private struct ReactAtomView: View {
    let isFilled: Bool
    let size: CGFloat

    var body: some View {
        let stroke = size * (isFilled ? 0.10 : 0.075)
        ZStack {
            ForEach(0..<3, id: \.self) { index in
                Ellipse()
                    .stroke(.foreground, lineWidth: stroke)
                    .frame(width: size * 0.92, height: size * 0.38)
                    .rotationEffect(.degrees(Double(index) * 60))
            }
            Circle()
                .fill(.foreground)
                .frame(width: size * 0.22, height: size * 0.22)
        }
        .frame(width: size, height: size)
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

