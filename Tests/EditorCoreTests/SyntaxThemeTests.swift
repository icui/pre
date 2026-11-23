import Foundation
import Testing
import EditorCore

struct SyntaxThemeTests {
    @Test func appearanceAndInheritance() throws {
        let data = Data(##"{"colors":{"keyword":{"light":"#101820","dark":"purple"},"constant":"green"}}"##.utf8)
        let theme = try JSONDecoder().decode(SyntaxTheme.self, from: data)
        #expect(theme.color(for: .markupHeading, dark: false) == .rgb(0x101820))
        #expect(theme.color(for: .markupHeading, dark: true) == .system("purple"))
        #expect(theme.color(for: .constant, dark: true) == .system("green"))
        #expect(theme.color(for: .comment, dark: true) == nil)
    }

    @Test func malformedFilesLeaveValidThemesAvailable() throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let values = [##"{"colors":{}}"##, ##"{"colors":{"typo":"blue"}}"##,
                      ##"{"colors":{"keyword":"#12345Z"}}"##, ##"{"colors":{"keyword":{"dark":"red"}}}"##, "{"]
        for (index, value) in values.enumerated() {
            try Data(value.utf8).write(to: dir.appending(path: "\(index).json"))
        }
        let result = SyntaxFiles<SyntaxTheme>(in: [dir.appending(path: "missing"), dir])
        #expect(result.files.map(\.url.lastPathComponent) == ["0.json"])
        #expect(result.problems.count == 4)
        for i in 1...4 { #expect(result.problems.contains { $0.contains("\(i).json") }) }
    }
}
