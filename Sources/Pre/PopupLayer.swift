import EditorCore
import SwiftUI

/// Sidebar label drawn above the card during the beginning of an opening swipe.
struct PopupRowLabel: View {
    let popup: SwipeController.Popup
    let frame: CGRect
    let target: CGRect

    var body: some View {
        let e = min(max(popup.fraction, 0), 1)
        let source = popup.sourceFrame
        let scale = target.width > 0 ? frame.width / target.width : 1
        let titleLeft = frame.minX + PopupMetrics.titleInset * scale
        let titleMidY = frame.minY + PopupMetrics.headerHeight * scale / 2
        let t = PopupHandoff.ramp(e, 0, 0.3)
        SmartEntryRow(entry: popup.entry, selectionIsEmphasized: false)
            .frame(width: source.width, height: source.height)
            .position(x: source.midX + (titleLeft - source.minX) * t,
                      y: source.midY + (titleMidY - source.midY) * t)
            .opacity(1 - PopupHandoff.ramp(e, 0.05, 0.3))
            .allowsHitTesting(false)
    }

}

struct EntryCard: View {
    let entry: SmartEntry?
    let isPopup: Bool
    @EnvironmentObject private var window: WorkspaceWindowModel
    /// 0 looks like the sidebar row, 1 is the open popup.
    let fraction: Double
    /// 0 when floating as a popup, 1 when docked as a pane.
    var paneFraction: Double = 1
    /// The card's current size.
    let size: CGSize
    /// The popup content is laid out once at its final size and scaled with the card, so it
    /// reads as one object growing rather than a window being uncovered, and nothing reflows.
    let fullSize: CGSize
    let close: () -> Void
    /// Views only: minimizes the view directly into the sidebar without closing its buffer.
    var minimize: (() -> Void)?
    /// Popups only: turns the popup into a view.
    var expand: (() -> Void)?
    var beginDrag: () -> Void = {}
    var endDrag: () -> Void = {}

    var body: some View {
        let radius = 6 + (PopupMetrics.cornerRadius - 6) * fraction
        // Never scale content above 1: in a spring's overshoot only the surface grows, around
        // content that stays put. AppKit lists (the Projects explorer) align row heights to
        // pixels at the scale they last saw and don't re-tile as it settles back to 1, so
        // scaling past 1 left rows a fraction of a point apart until they snapped at the end.
        let rawScale = fullSize.width > 0 ? size.width / fullSize.width : 1
        let scale = min(rawScale, 1)
        // The card's surface and content arrive early, while the row's label (drawn above the
        // card by `PopupRowLabel`) hands off to the header title.
        let surface = PopupHandoff.ramp(fraction, 0, 0.25)
        let contentOpacity = PopupHandoff.ramp(fraction, 0.1, 0.45)
        let floatWeight = isPopup ? (1 - min(max(paneFraction, 0), 1)) : 0
        RoundedRectangle(cornerRadius: radius)
            .fill(Color(nsColor: .entryCardBackground).opacity(surface))
            .overlay(alignment: .topLeading) {
                content
                    .frame(width: fullSize.width, height: fullSize.height)
                    .scaleEffect(scale, anchor: .topLeading)
                    .frame(width: size.width, height: size.height, alignment: rawScale > 1 ? .center : .topLeading)
                    .opacity(contentOpacity)
            }
            .clipShape(.rect(cornerRadius: radius))
            .overlay {
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(.separator, lineWidth: 0.5)
                    .opacity(surface)
            }
            .shadow(color: .black.opacity((0.10 + 0.12 * floatWeight) * fraction),
                    radius: (3 + 13 * floatWeight) * fraction, y: (1 + 5 * floatWeight) * fraction)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(isPopup ? "Popup" : "View"): \(entry?.title ?? "View")")
    }

    private var title: some View {
        Label(entry?.title ?? "View", systemImage: entry?.kind.symbolName ?? "rectangle")
            .lineLimit(1)
            .font(.headline)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
    }

    private var content: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                title.overlay {
                    if let entry {
                        EntryDragPointer(entry: entry, beginDrag: beginDrag, endDrag: endDrag)
                    }
                }
                if let entry, window.hasGitChanges(entry) {
                    let showing = window.showsChanges(entry)
                    Button { window.toggleChanges(entry) } label: {
                        Image(systemName: showing ? "doc.text" : "plusminus.circle")
                    }
                    .buttonStyle(FlatToolbarButtonStyle())
                    .help(showing ? "Show File" : "Show Changes")
                    .accessibilityLabel(showing ? "Show File" : "Show Changes")
                }
                if let minimize {
                    Button(action: minimize) {
                        Image(systemName: "minus")
                    }
                    .buttonStyle(FlatToolbarButtonStyle())
                    .help("Minimize to Sidebar")
                    .accessibilityLabel("Minimize to Sidebar")
                }
                if let expand {
                    Button(action: expand) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                    }
                    .buttonStyle(FlatToolbarButtonStyle())
                    .help("Expand to View")
                    .accessibilityLabel("Expand to View")
                }
                Button(action: close) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(FlatToolbarButtonStyle())
                .keyboardShortcut(isPopup ? .cancelAction : nil)
                .help(isPopup ? "Close Popup" : "Close View")
                .accessibilityLabel(isPopup ? "Close Popup" : "Close View")
            }
            .padding(.horizontal, PopupMetrics.titleInset)
            .frame(height: PopupMetrics.headerHeight)
            Divider()
            MainArea(entry: entry, model: window)
                .id(entry?.id)
                .transition(.opacity)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Fades used by the transform between the sidebar row and the popup card.
enum PopupHandoff {
    /// 0 below `start`, 1 above `end`, smooth in between.
    static func ramp(_ x: Double, _ start: Double, _ end: Double) -> Double {
        let t = min(max((x - start) / (end - start), 0), 1)
        return t * t * (3 - 2 * t)
    }
}

enum PopupMetrics {
    static let headerHeight: CGFloat = 44
    /// The header title's leading inset; the popup opens so the title lands on the row label.
    static let titleInset: CGFloat = 12
    /// The open card's corner radius; at the row it starts near the selection pill's.
    static let cornerRadius: CGFloat = 14
    /// Width of the sidebar row icon column (`SmartEntryRow` uses `.frame(width: 24)`).
    static let sidebarIconWidth: CGFloat = 24
}

extension NSColor {
    /// Lift dark cards above the system under-page surface. Resolve for the drawing
    /// appearance so embedded AppKit editors and SwiftUI cards change together.
    static let entryCardBackground = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            let base = NSColor.underPageBackgroundColor.usingColorSpace(.sRGB)
            return base?.blended(withFraction: 0.045, of: .white) ?? .controlBackgroundColor
        }
        return .controlBackgroundColor
    }
}
