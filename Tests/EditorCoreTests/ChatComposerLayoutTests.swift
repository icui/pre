import CoreGraphics
import Testing
@testable import EditorCore
@testable import PreAgents

@Suite("ChatComposerGeometry")
struct ChatComposerLayoutTests {
    private let geometry = ChatComposerGeometry(minInlineFieldWidth: 180, spacing: 8, rowSpacing: 8, rowHeight: 28)
    private let addSize = CGSize(width: 18, height: 18)
    private let pickersSize = CGSize(width: 240, height: 22)
    private let sendSize = CGSize(width: 24, height: 24)

    @Test("Wide container keeps composer on a single row with controls bottom-aligned")
    func wideInlineLayout() {
        // Controls + 3 gaps = 18 + 240 + 24 + 24 = 306. At 540pt, field gets 234pt (>= 180).
        let layout = geometry.layout(
            containerWidth: 540,
            addSize: addSize,
            pickersIdealSize: pickersSize,
            sendSize: sendSize,
            measureField: { CGSize(width: $0, height: 18) },
            measurePickers: { CGSize(width: $0, height: 22) }
        )

        #expect(!layout.isStacked)
        #expect(layout.fieldFrame.width == 234)
        #expect(layout.fieldFrame.minX == 26)
        #expect(layout.pickersFrame.minX == layout.fieldFrame.maxX + 8)
        #expect(layout.sendFrame.maxX == 540)
        #expect(layout.totalSize == CGSize(width: 540, height: 28))
        #expect(layout.addFrame.midY == layout.sendFrame.midY)
        #expect(layout.fieldFrame.midY == layout.sendFrame.midY)
    }

    @Test("Multiline field in inline mode grows upward while controls stay at the bottom")
    func multilineInlineLayout() {
        let layout = geometry.layout(
            containerWidth: 540,
            addSize: addSize,
            pickersIdealSize: pickersSize,
            sendSize: sendSize,
            measureField: { CGSize(width: $0, height: 64) },
            measurePickers: { CGSize(width: $0, height: 22) }
        )

        #expect(!layout.isStacked)
        #expect(layout.totalSize.height == 64)
        #expect(layout.fieldFrame.minY == 0)
        #expect(layout.sendFrame.midY == 50)
        #expect(layout.addFrame.midY == layout.sendFrame.midY)
    }

    @Test("Narrow container wraps field onto full-width top row above controls")
    func narrowStackedLayout() {
        // At 420pt, inline field would be 420 - 306 = 114pt (< 180), so it stacks.
        let layout = geometry.layout(
            containerWidth: 420,
            addSize: addSize,
            pickersIdealSize: pickersSize,
            sendSize: sendSize,
            measureField: { CGSize(width: $0, height: 18) },
            measurePickers: { CGSize(width: $0, height: 22) }
        )

        #expect(layout.isStacked)
        #expect(layout.fieldFrame.minX == 0)
        #expect(layout.fieldFrame.width == 420)
        #expect(layout.addFrame.minX == 0)
        #expect(layout.sendFrame.maxX == 420)
        #expect(layout.pickersFrame.maxX == layout.sendFrame.minX - 8)
        #expect(layout.addFrame.midY == layout.sendFrame.midY)
        #expect(layout.addFrame.minY > layout.fieldFrame.maxY)
        #expect(layout.totalSize == CGSize(width: 420, height: 28 + 8 + 28))
    }

    @Test("Very narrow container clamps pickers width so add and send never overlap")
    func veryNarrowClampsPickers() {
        let layout = geometry.layout(
            containerWidth: 220,
            addSize: addSize,
            pickersIdealSize: pickersSize,
            sendSize: sendSize,
            measureField: { CGSize(width: $0, height: 18) },
            measurePickers: { CGSize(width: $0, height: 22) }
        )

        #expect(layout.isStacked)
        #expect(layout.pickersFrame.width == 162)
        #expect(layout.pickersFrame.minX >= layout.addFrame.maxX + 8)
        #expect(layout.pickersFrame.maxX <= layout.sendFrame.minX - 8)
    }
}
