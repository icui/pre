import AppKit
import EditorCore
import PreWorkspaceUI
import SwiftUI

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
        case .vector, .badged:
            let canvas = pointSize * 1.4
            let view = IconGlyphView(glyph: glyph, isFilled: false, size: pointSize)
                .foregroundStyle(.black)
                .frame(width: canvas, height: canvas)
            let renderer = ImageRenderer(content: view)
            renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
            guard let cg = renderer.cgImage else { return nil }
            let image = NSImage(cgImage: cg, size: NSSize(width: canvas, height: canvas))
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
