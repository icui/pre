import EditorCore
import SwiftUI

/// Floats a popup over the window, opening at the pointer. The card is the entry itself: at fraction 0 it sits
/// exactly on the sidebar row and looks like it, and as the fraction rises (under the
/// fingers during a right swipe, or animated) it grows into the popup frame. With Reduce
/// Motion it stays at the popup frame and crossfades instead.
struct PopupLayer: View {
    @ObservedObject var controller: SwipeController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let popup = controller.popup {
            let target = controller.targetFrame(for: popup)
            let f = popup.fraction
            let e = min(max(f, 0), 1)
            let x = popup.expansion
            let frame = popup.expandFrame.map { Self.interpolate(target, $0, reduceMotion ? 1 : x) }
                ?? (reduceMotion ? target : Self.interpolate(popup.sourceFrame, target, f))
            ZStack {
                // The window dims as the popup takes focus; clicking outside closes it.
                Color.black.opacity(0.12 * e * (1 - x))
                    .contentShape(.rect)
                    .allowsHitTesting(popup.isPresented)
                    .onTapGesture { controller.dismissPopup() }
                // Expanding, the card grows into its view and fades to reveal it: the view
                // already holds the text, so the card's own content is empty by then.
                EntryCard(entry: popup.entry, isPopup: true, fraction: reduceMotion ? 1 : e, size: frame.size,
                          fullSize: popup.isExpanding ? frame.size : target.size,
                          close: { controller.dismissPopup() }, expand: { controller.expandPopup() })
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
                    .opacity((reduceMotion ? e : 1) * (1 - x))
                    .allowsHitTesting(popup.isPresented)
                if !reduceMotion {
                    // The sidebar row's look, so the transform starts exactly on the row. It
                    // keeps the row's size and travels on its own path to the scaled header
                    // title, easing out of the row so the first frames don't move it at all.
                    let source = popup.sourceFrame
                    let scale = target.width > 0 ? frame.width / target.width : 1
                    let titleLeft = frame.minX + PopupMetrics.titleInset * scale
                    let titleMidY = frame.minY + PopupMetrics.headerHeight * scale / 2
                    let t = PopupHandoff.ramp(e, 0, 0.3)
                    SmartEntryRow(entry: popup.entry,
                                  selectionIsEmphasized: popup.sourceSelectionIsEmphasized)
                        .frame(width: source.width, height: source.height)
                        .position(x: source.midX + (titleLeft - source.minX) * t,
                                  y: source.midY + (titleMidY - source.midY) * t)
                        .opacity(1 - PopupHandoff.ramp(e, 0.05, 0.3))
                        .allowsHitTesting(false)
                }
            }
        }
    }

    /// Linear between the two frames; beyond 1 it keeps growing about the target's center.
    static func interpolate(_ a: CGRect, _ b: CGRect, _ t: Double) -> CGRect {
        if t > 1 {
            return b.insetBy(dx: -b.width * (t - 1) / 2, dy: -b.height * (t - 1) / 2)
        }
        func mix(_ x: CGFloat, _ y: CGFloat) -> CGFloat { x + (y - x) * t }
        return CGRect(x: mix(a.minX, b.minX), y: mix(a.minY, b.minY),
                      width: mix(a.width, b.width), height: mix(a.height, b.height))
    }
}

struct EntryCard: View {
    let entry: SmartEntry?
    let isPopup: Bool
    @EnvironmentObject private var window: WorkspaceWindowModel
    /// 0 looks like the sidebar row, 1 is the open popup.
    let fraction: Double
    /// The card's current size.
    let size: CGSize
    /// The popup content is laid out once at its final size and scaled with the card, so it
    /// reads as one object growing rather than a window being uncovered, and nothing reflows.
    let fullSize: CGSize
    let close: () -> Void
    /// Popups only: turns the popup into a view.
    var expand: (() -> Void)?

    var body: some View {
        let radius = 6 + (PopupMetrics.cornerRadius - 6) * fraction
        let scale = fullSize.width > 0 ? size.width / fullSize.width : 1
        // The card's surface and content arrive early, while the row's label (drawn above the
        // card by `PopupLayer`) hands off to the header title.
        let surface = PopupHandoff.ramp(fraction, 0, 0.25)
        let contentOpacity = PopupHandoff.ramp(fraction, 0.1, 0.45)
        RoundedRectangle(cornerRadius: radius)
            .fill(Color(nsColor: .entryCardBackground).opacity(surface))
            .overlay(alignment: .topLeading) {
                content
                    .frame(width: fullSize.width, height: fullSize.height)
                    .scaleEffect(scale, anchor: .topLeading)
                    .frame(width: size.width, height: size.height, alignment: .topLeading)
                    .opacity(contentOpacity)
            }
            .clipShape(.rect(cornerRadius: radius))
            .overlay {
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(.separator, lineWidth: 0.5)
                    .opacity(surface)
            }
            .shadow(color: .black.opacity((isPopup ? 0.22 : 0.10) * fraction),
                    radius: (isPopup ? 16 : 3) * fraction, y: (isPopup ? 6 : 1) * fraction)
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
                    if let entry, !isPopup {
                        EntryDragPointer(entry: entry)
                    }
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
