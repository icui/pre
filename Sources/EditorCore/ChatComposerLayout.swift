import CoreGraphics

/// Responsive geometry for the chat composer bar: keeps the message field and controls on one row
/// when the field has at least `minInlineFieldWidth`, and stacks the message field onto its own
/// full-width row above the controls when the pane is narrower.
public struct ChatComposerGeometry: Equatable, Sendable {
    public struct Layout: Equatable, Sendable {
        public let isStacked: Bool
        public let addFrame: CGRect
        public let fieldFrame: CGRect
        public let pickersFrame: CGRect
        public let sendFrame: CGRect
        public let totalSize: CGSize
    }

    public var minInlineFieldWidth: CGFloat
    public var spacing: CGFloat
    public var rowSpacing: CGFloat
    public var rowHeight: CGFloat

    public init(
        minInlineFieldWidth: CGFloat = 180,
        spacing: CGFloat = 8,
        rowSpacing: CGFloat = 8,
        rowHeight: CGFloat = 28
    ) {
        self.minInlineFieldWidth = minInlineFieldWidth
        self.spacing = spacing
        self.rowSpacing = rowSpacing
        self.rowHeight = rowHeight
    }

    public func isStacked(
        containerWidth: CGFloat,
        addWidth: CGFloat,
        pickersWidth: CGFloat,
        sendWidth: CGFloat
    ) -> Bool {
        guard containerWidth.isFinite else { return false }
        let inlineFieldWidth = containerWidth - addWidth - pickersWidth - sendWidth - spacing * 3
        return inlineFieldWidth < minInlineFieldWidth
    }

    public func layout(
        containerWidth: CGFloat,
        addSize: CGSize,
        pickersIdealSize: CGSize,
        sendSize: CGSize,
        measureField: (_ width: CGFloat) -> CGSize,
        measurePickers: (_ maxWidth: CGFloat) -> CGSize
    ) -> Layout {
        let width = max(0, containerWidth)
        let stacked = isStacked(
            containerWidth: width,
            addWidth: addSize.width,
            pickersWidth: pickersIdealSize.width,
            sendWidth: sendSize.width
        )

        if !stacked {
            let fieldWidth = max(0, width - addSize.width - pickersIdealSize.width - sendSize.width - spacing * 3)
            let fieldSize = measureField(fieldWidth)
            let controlsHeight = max(rowHeight, addSize.height, pickersIdealSize.height, sendSize.height)
            let totalHeight = max(controlsHeight, fieldSize.height)
            let controlsCenterY = totalHeight - controlsHeight / 2

            let addFrame = CGRect(
                x: 0,
                y: controlsCenterY - addSize.height / 2,
                width: addSize.width,
                height: addSize.height
            )
            let fieldY = fieldSize.height <= controlsHeight
                ? controlsCenterY - fieldSize.height / 2
                : 0
            let fieldFrame = CGRect(
                x: addSize.width + spacing,
                y: fieldY,
                width: fieldWidth,
                height: fieldSize.height
            )
            let sendFrame = CGRect(
                x: width - sendSize.width,
                y: controlsCenterY - sendSize.height / 2,
                width: sendSize.width,
                height: sendSize.height
            )
            let pickersFrame = CGRect(
                x: sendFrame.minX - spacing - pickersIdealSize.width,
                y: controlsCenterY - pickersIdealSize.height / 2,
                width: pickersIdealSize.width,
                height: pickersIdealSize.height
            )
            return Layout(
                isStacked: false,
                addFrame: addFrame,
                fieldFrame: fieldFrame,
                pickersFrame: pickersFrame,
                sendFrame: sendFrame,
                totalSize: CGSize(width: width, height: totalHeight)
            )
        }

        let fieldSize = measureField(width)
        let fieldRowHeight = max(rowHeight, fieldSize.height)
        let fieldY = fieldSize.height <= rowHeight ? (rowHeight - fieldSize.height) / 2 : 0
        let fieldFrame = CGRect(
            x: 0,
            y: fieldY,
            width: width,
            height: fieldSize.height
        )

        let maxPickersWidth = max(0, width - addSize.width - sendSize.width - spacing * 2)
        let pickersSize: CGSize
        if pickersIdealSize.width <= maxPickersWidth {
            pickersSize = pickersIdealSize
        } else {
            let measured = measurePickers(maxPickersWidth)
            pickersSize = CGSize(width: min(measured.width, maxPickersWidth), height: measured.height)
        }

        let controlsHeight = max(rowHeight, addSize.height, pickersSize.height, sendSize.height)
        let controlsTop = fieldRowHeight + rowSpacing
        let controlsCenterY = controlsTop + controlsHeight / 2

        let addFrame = CGRect(
            x: 0,
            y: controlsCenterY - addSize.height / 2,
            width: addSize.width,
            height: addSize.height
        )
        let sendX = max(addSize.width + spacing, width - sendSize.width)
        let sendFrame = CGRect(
            x: sendX,
            y: controlsCenterY - sendSize.height / 2,
            width: sendSize.width,
            height: sendSize.height
        )
        let pickersX = max(addSize.width + spacing, sendFrame.minX - spacing - pickersSize.width)
        let pickersFrame = CGRect(
            x: pickersX,
            y: controlsCenterY - pickersSize.height / 2,
            width: pickersSize.width,
            height: pickersSize.height
        )

        return Layout(
            isStacked: true,
            addFrame: addFrame,
            fieldFrame: fieldFrame,
            pickersFrame: pickersFrame,
            sendFrame: sendFrame,
            totalSize: CGSize(width: width, height: controlsTop + controlsHeight)
        )
    }
}
