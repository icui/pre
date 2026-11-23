import AppKit
import Combine
import EditorCore
import Synchronization

@MainActor
final class SyntaxPreferences: ObservableObject {
    static let shared = SyntaxPreferences()
    static let support = URL.applicationSupportDirectory.appending(path: "Pre")
    static let languages = support.appending(path: "Languages")
    static let themes = support.appending(path: "Themes")
    @Published private(set) var choices: [String: SyntaxTheme] = [:]
    @Published private(set) var problems: [String] = []
    @Published var selection = UserDefaults.standard.string(forKey: "PreSyntaxTheme") ?? "" {
        didSet {
            UserDefaults.standard.set(selection, forKey: "PreSyntaxTheme")
            apply()
        }
    }
    let languagesChanged = PassthroughSubject<Void, Never>()
    let themeChanged = PassthroughSubject<Void, Never>()
    private var watcher: FolderWatcher?

    private init() {
        for dir in [Self.languages, Self.themes] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        watcher = FolderWatcher(folders: [Self.support]) { [weak self] events in
            if Self.affects(Self.languages, events) { self?.languagesChanged.send() }
            if Self.affects(Self.themes, events) { self?.reloadThemes() }
        }
        reloadThemes()
    }

    static func affects(_ directory: URL, _ events: [DiskEvent]) -> Bool {
        events.contains { DiskChanges.url($0.url, isAtOrUnder: directory) || DiskChanges.url(directory, isAtOrUnder: $0.url) }
    }

    private func reloadThemes() {
        let result = SyntaxFiles<SyntaxTheme>(in: [Self.themes])
        choices = Dictionary(uniqueKeysWithValues: result.files.map { ($0.url.lastPathComponent, $0.value) })
        problems = result.problems
        apply()
    }

    private func apply() {
        SyntaxColors.active.withLock { $0 = choices[selection] }
        themeChanged.send()
    }
}

enum SyntaxColors {
    static let active = Mutex<SyntaxTheme?>(nil)
    static let byKind = Dictionary(uniqueKeysWithValues: SyntaxKind.allCases.map { kind in
        (kind, NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            switch active.withLock({ $0?.color(for: kind, dark: dark) }) {
            case .rgb(let rgb):
                return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                               blue: CGFloat(rgb & 255) / 255, alpha: 1)
            case .system(let name):
                return ["red": .systemRed, "blue": .systemBlue, "green": .systemGreen, "teal": .systemTeal,
                        "orange": .systemOrange, "purple": .systemPurple, "secondaryLabel": .secondaryLabelColor][name] ?? .textColor
            case nil: return kind.defaultColor
            }
        })
    })
}
