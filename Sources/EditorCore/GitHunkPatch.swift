import Foundation

/// One ordinary file diff. Keep the original bytes, including CRLF and Git's
/// missing-newline markers, when constructing the patch for the index.
public struct GitHunkPatch {
    public let header: Data
    public let hunks: [Data]

    public init?(_ data: Data) {
        let marker = Data("@@ ".utf8)
        var starts = [Int]()
        var start = data.startIndex
        while start < data.endIndex {
            let line = data[start...].prefix { $0 != 10 }
            if line.starts(with: marker) { starts.append(start) }
            if start != data.startIndex && line.starts(with: "diff ".utf8) { return nil }
            start = min(line.endIndex + 1, data.endIndex)
        }
        guard let first = starts.first else { return nil }
        let header = data[..<first]
        let lines = String(decoding: header, as: UTF8.self).components(separatedBy: "\n")
        // Exclude mode changes, renames and other metadata that would be
        // applied alongside the selected text. Whole-file actions cover those.
        guard lines.first?.hasPrefix("diff --git ") == true,
              lines.dropFirst().dropLast().allSatisfy({ line in
                  ["index ", "--- ", "+++ ", "new file mode 100", "deleted file mode 100"].contains(where: line.hasPrefix)
              }),
              lines.contains(where: { $0.hasPrefix("+++ ") }),
              !lines.contains(where: { $0.hasPrefix("index ") && $0.hasSuffix(" 160000") })
        else { return nil }
        self.header = header
        self.hunks = zip(starts, starts.dropFirst() + [data.endIndex]).map { data[$0..<$1] }
    }

    public func patch(for index: Int) -> Data { header + hunks[index] }
}
