// Pre: the text under the pointer, for the file links Pre detects itself.
#if os(macOS) || os(iOS) || os(visionOS)
import Foundation
import CoreGraphics

public extension Terminal {
    /// The whole line at `row` of what's displayed (counted from the first line still kept), joined over
    /// the rows it wraps across, and where `column` falls in it. One character per cell: the second
    /// cell of a wide character is NUL, an empty one a space.
    func wrappedLine(atBufferRow row: Int, column: Int) -> (text: String, column: Int)? {
        let lines = displayBuffer.lines
        guard row >= 0, row < lines.count else { return nil }
        var first = row, last = row
        while first > 0, lines[first].isWrapped { first -= 1 }
        while last + 1 < lines.count, lines[last + 1].isWrapped { last += 1 }
        var text = "", offset = column
        for index in first...last {
            let line = lines[index]
            let width = min(cols, line.count)
            if index < row { offset += width }
            for cell in 0..<(index == last ? min(width, line.getTrimmedLength()) : width) {
                if line[cell].code != 0 {
                    text.append(getCharacter(for: line[cell]))
                } else {
                    text.append(cell > 0 && line[cell - 1].width == 2 ? "\0" : " ")
                }
            }
        }
        return (text, offset)
    }
}

public extension Terminal {
    /// Where the hyperlink the program itself marked (OSC 8) at a cell leads, whatever its text says.
    func explicitLink(atBufferRow row: Int, column: Int) -> String? {
        link(at: .buffer(Position(col: column, row: row)), mode: .explicitOnly)
    }
}

#if os(iOS) || os(visionOS)
public extension TerminalView {
    /// The line at a point in the view's own coordinates.
    func wrappedLine(at point: CGPoint) -> (text: String, column: Int)? {
        let hit = calculateTapHit(point: point).grid
        return getTerminal().wrappedLine(atBufferRow: hit.row, column: hit.col)
    }

    func explicitLink(at point: CGPoint) -> String? {
        let hit = calculateTapHit(point: point).grid
        return getTerminal().explicitLink(atBufferRow: hit.row, column: hit.col)
    }
}
#endif
#endif
