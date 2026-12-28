import Foundation
import SwiftUI

// Parts of the file previews both apps share.

/// Subtle toolbar strip for preview panes (zoom, checkerboard, reload, open externally).
public struct PreviewStatusBar<Content: View>: View {
    private let content: () -> Content

    public init(@ViewBuilder content: @escaping () -> Content) { self.content = content }

    public var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                content()
            }
            .font(.caption)
            .foregroundStyle(.paneSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(PaneColors.cardBackground)
        }
    }
}

/// Light/dark checkerboard pattern for inspecting transparent images and SVGs.
public struct TransparencyCheckerboard: View {
    @Environment(\.colorScheme) private var colorScheme

    public init() {}

    public var body: some View {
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

/// Says that a host's HTML is shown with this device's copies of the files it refers to.
public struct LocalPageFilesNote: View {
    public init() {}

    public var body: some View {
        Text("·")
        Text("Images, styles and scripts are from this device").lineLimit(1)
    }
}

public func formatByteSize(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

public func fileByteSize(_ url: URL) -> Int64? {
    guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]), let size = values.fileSize else { return nil }
    return Int64(size)
}

/// Page that centers an SVG and fits it to the view.
public enum SVGPreviewPage {
    public static func html(_ svg: String, zoom: Double = 1) -> String {
        """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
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

public enum CSVTableParser {
    public struct Table: Equatable, Sendable {
        public let headers: [String]
        public let rows: [[String]]
        public let truncated: Bool

        public init(headers: [String] = [], rows: [[String]] = [], truncated: Bool = false) {
            self.headers = headers
            self.rows = rows
            self.truncated = truncated
        }
    }

    /// Reads `text` as tab-separated for a `.tsv` file, otherwise comma-separated.
    public static func parse(_ text: String, for url: URL, maxRows: Int = 500) -> Table {
        parse(text, delimiter: url.pathExtension.lowercased() == "tsv" ? "\t" : ",", maxRows: maxRows)
    }

    private static func parse(_ text: String, delimiter: Character, maxRows: Int) -> Table {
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
                } else if ch.isNewline { // Includes CRLF, which is a single Character.
                    finishRow()
                    if rows.count > maxRows {
                        truncated = true
                        break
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

/// The rows of a CSV or TSV file with numbered lines.
public struct CSVTableGrid: View {
    let table: CSVTableParser.Table

    public init(table: CSVTableParser.Table) { self.table = table }

    public var body: some View {
        ScrollView([.horizontal, .vertical]) {
            let colCount = max(table.headers.count, table.rows.map(\.count).max() ?? 0)
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    Text("#")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.paneSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .frame(minWidth: 36, alignment: .trailing)
                    ForEach(0..<colCount, id: \.self) { col in
                        Text(col < table.headers.count ? table.headers[col] : "")
                            .font(.callout.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(minWidth: 90, alignment: .leading)
                    }
                }
                .background(.fill.quaternary)

                Divider()

                ForEach(table.rows.indices, id: \.self) { rowIndex in
                    let row = table.rows[rowIndex]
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
}

/// “CSV · 12 rows, 3 columns” for the status bar.
public struct CSVTableSummary: View {
    let table: CSVTableParser.Table
    let url: URL

    public init(table: CSVTableParser.Table, url: URL) {
        self.table = table
        self.url = url
    }

    public var body: some View {
        Text(url.pathExtension.lowercased() == "tsv" ? "TSV" : "CSV")
        Text("·")
        Text("\(table.rows.count)\(table.truncated ? "+" : "") rows, \(table.headers.count) columns")
    }
}
