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
    static let skills = support.appending(path: "skills")

    @Published private(set) var choices: [String: SyntaxTheme] = [:]
    @Published private(set) var problems: [String] = []
    @Published var selection: String {
        didSet {
            guard selection != oldValue else { return }
            if !isSyncingFromSettings {
                SettingsManager.shared.setGlobal(.string(selection), forKey: SettingKey.editorTheme.rawValue)
            }
            apply()
        }
    }
    let languagesChanged = PassthroughSubject<Void, Never>()
    let themeChanged = PassthroughSubject<Void, Never>()
    let globalSkillsChanged = PassthroughSubject<Void, Never>()

    private var watcher: FolderWatcher?
    private var palettes: [String: [SyntaxKind: NSColor]] = [:]
    private var isSyncingFromSettings = false
    private var subscriptions = Set<AnyCancellable>()

    private init() {
        self.selection = SettingsManager.shared.globalResolved().string(for: .editorTheme)
        for dir in [Self.languages, Self.themes] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        watcher = FolderWatcher(folders: [Self.support]) { [weak self] events in
            if Self.affects(Self.languages, events) { self?.languagesChanged.send() }
            if Self.affects(Self.themes, events) { self?.reloadThemes() }
            if Self.affects(Self.skills, events) { self?.globalSkillsChanged.send() }
        }
        SettingsManager.shared.globalChanged
            .sink { [weak self] in
                self?.syncFromSettings()
            }
            .store(in: &subscriptions)
        reloadThemes()
    }

    static func affects(_ directory: URL, _ events: [DiskEvent]) -> Bool {
        events.contains { DiskChanges.url($0.url, isAtOrUnder: directory) || DiskChanges.url(directory, isAtOrUnder: $0.url) }
    }

    /// Returns a dynamic light/dark palette for `themeName` (falling back to built-in colors).
    func palette(forThemeName name: String) -> [SyntaxKind: NSColor] {
        guard !name.isEmpty, let theme = choices[name] else {
            return SyntaxColors.defaultPalette
        }
        if let cached = palettes[name] {
            return cached
        }
        let built = SyntaxColors.makePalette(for: theme)
        palettes[name] = built
        return built
    }

    private func syncFromSettings() {
        let next = SettingsManager.shared.globalResolved().string(for: .editorTheme)
        guard next != selection else { return }
        isSyncingFromSettings = true
        selection = next
        isSyncingFromSettings = false
        apply()
    }

    private func reloadThemes() {
        let result = SyntaxFiles<SyntaxTheme>(in: [Self.themes])
        choices = Dictionary(uniqueKeysWithValues: result.files.map { ($0.url.lastPathComponent, $0.value) })
        palettes.removeAll()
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

    static let defaultPalette: [SyntaxKind: NSColor] = makePalette(for: nil)

    static let byKind: [SyntaxKind: NSColor] = Dictionary(uniqueKeysWithValues: SyntaxKind.allCases.map { kind in
        (kind, NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return resolveColor(active.withLock({ $0?.color(for: kind, dark: dark) }), fallback: kind.defaultColor)
        })
    })

    static func makePalette(for theme: SyntaxTheme?) -> [SyntaxKind: NSColor] {
        guard let theme else {
            return Dictionary(uniqueKeysWithValues: SyntaxKind.allCases.map { ($0, $0.defaultColor) })
        }
        return Dictionary(uniqueKeysWithValues: SyntaxKind.allCases.map { kind in
            (kind, NSColor(name: nil) { appearance in
                let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                return resolveColor(theme.color(for: kind, dark: dark), fallback: kind.defaultColor)
            })
        })
    }

    private static func resolveColor(_ color: SyntaxTheme.Color?, fallback: NSColor) -> NSColor {
        switch color {
        case .rgb(let rgb):
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        case .system(let name):
            return ["red": .systemRed, "blue": .systemBlue, "green": .systemGreen, "teal": .systemTeal,
                    "orange": .systemOrange, "purple": .systemPurple, "secondaryLabel": .paneSecondaryLabel][name] ?? .textColor
        case nil:
            return fallback
        }
    }
}
