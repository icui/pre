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
            let frame = reduceMotion ? target : Self.interpolate(popup.sourceFrame, target, f)
            ZStack {
                // The window dims as the popup takes focus; clicking outside closes it.
                Color.black.opacity(0.12 * e)
                    .contentShape(.rect)
                    .allowsHitTesting(popup.isPresented)
                    .onTapGesture { controller.dismissPopup() }
                PopupCard(entry: popup.entry, fraction: reduceMotion ? 1 : e, size: frame.size,
                          rowHeight: popup.sourceFrame.height,
                          fullSize: target.size, close: { controller.dismissPopup() })
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
                    .opacity(reduceMotion ? e : 1)
                    .allowsHitTesting(popup.isPresented)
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

private struct PopupCard: View {
    let entry: SmartEntry
    /// 0 looks like the sidebar row, 1 is the open popup.
    let fraction: Double
    /// The card's current size.
    let size: CGSize
    /// The sidebar row's height, where the row label's band starts.
    let rowHeight: CGFloat
    /// The popup content is laid out once at its final size and scaled with the card, so it
    /// reads as one object growing rather than a window being uncovered, and nothing reflows.
    let fullSize: CGSize
    let close: () -> Void

    var body: some View {
        let radius = 6 + 8 * fraction
        let scale = fullSize.width > 0 ? size.width / fullSize.width : 1
        // The card's surface and content arrive early; the row's own label hands off to the
        // header title within the first third of the transform.
        let surface = PopupHandoff.ramp(fraction, 0, 0.25)
        let contentOpacity = PopupHandoff.ramp(fraction, 0.1, 0.45)
        RoundedRectangle(cornerRadius: radius)
            .fill(Color(nsColor: .windowBackgroundColor).opacity(surface))
            .overlay(alignment: .topLeading) {
                content
                    .frame(width: fullSize.width, height: fullSize.height)
                    .scaleEffect(scale, anchor: .topLeading)
                    .frame(width: size.width, height: size.height, alignment: .topLeading)
                    .opacity(contentOpacity)
            }
            .overlay(alignment: .topLeading) {
                // The sidebar row's look, so the card starts exactly where the row was.
                // Its band grows from the row's height to the scaled header's.
                SmartEntryRow(entry: entry, standalone: true)
                    .padding(.horizontal, PopupMetrics.titleInset * scale * fraction)
                    .frame(width: size.width,
                           height: min(size.height, rowHeight + (PopupMetrics.headerHeight * scale - rowHeight) * fraction))
                    .opacity(1 - PopupHandoff.ramp(fraction, 0.05, 0.3))
            }
            .clipShape(.rect(cornerRadius: radius))
            .overlay {
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(.separator, lineWidth: 0.5)
                    .opacity(surface)
            }
            .shadow(color: .black.opacity(0.35 * fraction), radius: 4 + 20 * fraction, y: 10 * fraction)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Popup: \(entry.title)")
    }



    private var content: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Label(entry.title, systemImage: entry.kind.symbolName)
                    .font(.headline)
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(FlatToolbarButtonStyle())
                .keyboardShortcut(.cancelAction)
                .help("Close Popup")
            }
            .padding(.horizontal, PopupMetrics.titleInset)
            .frame(height: PopupMetrics.headerHeight)
            Divider()
            MainArea(entry: entry)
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
}
