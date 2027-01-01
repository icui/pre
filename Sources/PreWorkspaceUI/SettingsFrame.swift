import EditorCore
import SwiftUI

/// A Settings category's name and icon. The ones both apps show are defined here, so they match;
/// an app adds its own in an extension.
public struct SettingsCategoryID: Hashable, Sendable {
    public let title: String
    public let symbolName: String

    public init(title: String, symbolName: String) {
        self.title = title
        self.symbolName = symbolName
    }

    public static let general = SettingsCategoryID(title: "General", symbolName: "gearshape")
    public static let sidebar = SettingsCategoryID(title: "Sidebar", symbolName: "sidebar.left")
    public static let editor = SettingsCategoryID(title: "Editor", symbolName: "text.alignleft")
    public static let keyboard = SettingsCategoryID(title: "Keyboard", symbolName: "keyboard")
    public static let agents = SettingsCategoryID(title: "Agents", symbolName: "cpu")
    public static let profiles = SettingsCategoryID(title: "Profiles", symbolName: "person.crop.rectangle.stack")
    public static let hosts = SettingsCategoryID(title: "Hosts", symbolName: "server.rack")
}

/// What an app lists in Settings: a category and what a search finds in it. The app draws the
/// category's sections in `SettingsFrame`'s `content`.
public struct SettingsCategory: Identifiable {
    public let id: SettingsCategoryID
    /// Heading above the first category of a group; nil for the ungrouped ones.
    let group: String?
    let settings: [SettingDescriptor]
    /// Words that find the parts of this category that aren't registered settings.
    let keywords: [String]
    let hasProblem: Bool
    let otherMatches: (SettingsQuery) -> Int

    public init(_ id: SettingsCategoryID, group: String? = nil, settings: [SettingDescriptor] = [], keywords: [String] = [],
                hasProblem: Bool = false, otherMatches: @escaping (SettingsQuery) -> Int = { _ in 0 }) {
        self.id = id
        self.group = group
        self.settings = settings
        self.keywords = keywords
        self.hasProblem = hasProblem
        self.otherMatches = otherMatches
    }

    func matchCount(_ query: SettingsQuery) -> Int {
        settings.filter(query.matches).count
            + (!keywords.isEmpty && query.matches(keywords: keywords) ? 1 : 0)
            + otherMatches(query)
    }
}

/// The text in the Settings filter. An empty one matches everything.
public struct SettingsQuery: Equatable, Sendable {
    public let text: String

    public init(_ text: String = "") {
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public var isEmpty: Bool { text.isEmpty }

    public func matches(_ descriptor: SettingDescriptor) -> Bool {
        isEmpty || [descriptor.title, descriptor.key, descriptor.description, descriptor.section.title]
            .contains { $0.lowercased().contains(text) }
    }

    public func matches(keywords: [String]) -> Bool {
        isEmpty || keywords.contains { $0.contains(text) || text.contains($0) }
    }
}

/// Which category Settings shows, its filter, and the row it points out.
@MainActor
open class SettingsNavigation: ObservableObject {
    @Published public var category: SettingsCategoryID = .general
    @Published public var searchQuery = ""
    /// The row to scroll to and highlight, for a few seconds.
    @Published public private(set) var highlightedKey: String?
    private var clearHighlight: Task<Void, Never>?

    public init() {}

    public func show(_ category: SettingsCategoryID) {
        searchQuery = ""
        self.category = category
    }

    /// Shows `category` and points out the row marked `settingRowHighlight(key:)`.
    public func highlight(_ key: String, in category: SettingsCategoryID) {
        show(category)
        highlightedKey = key
        clearHighlight?.cancel()
        clearHighlight = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.highlightedKey = nil
        }
    }

    /// Back to a fresh Settings, when its pane closes.
    open func reset() {
        clearHighlight?.cancel()
        highlightedKey = nil
        show(.general)
    }
}

/// A problem shown above every category, such as a settings file that can't be read.
public struct SettingsNotice {
    let message: String
    let detail: String?
    let action: (title: String, run: () -> Void)?

    public init(message: String, detail: String? = nil, action: (title: String, run: () -> Void)? = nil) {
        self.message = message
        self.detail = detail
        self.action = action
    }
}

/// The file being edited, named below the category list.
public struct SettingsFileLabel {
    let title: String
    let path: String
    let fullPath: String

    public init(title: String, path: String, fullPath: String) {
        self.title = title
        self.path = path
        self.fullPath = fullPath
    }
}

/// Settings on Mac and iPad: a filter and the categories beside the selected one's form, or above
/// it in a narrow pane. It knows only the categories it is given; `content` draws one of them for
/// a query, and `searchField` is the app's own text field, given its text and a number that
/// changes when it should take the keyboard.
public struct SettingsFrame<SearchField: View, Content: View>: View {
    @ObservedObject private var navigation: SettingsNavigation
    private let categories: [SettingsCategory]
    private let notice: SettingsNotice?
    private let file: SettingsFileLabel?
    private let searchField: (Binding<String>, Int) -> SearchField
    private let content: (SettingsCategoryID, SettingsQuery) -> Content

    public init(navigation: SettingsNavigation, categories: [SettingsCategory], notice: SettingsNotice? = nil, file: SettingsFileLabel? = nil,
                @ViewBuilder searchField: @escaping (Binding<String>, Int) -> SearchField,
                @ViewBuilder content: @escaping (SettingsCategoryID, SettingsQuery) -> Content) {
        self.navigation = navigation
        self.categories = categories
        self.notice = notice
        self.file = file
        self.searchField = searchField
        self.content = content
    }

    #if os(iOS)
    private static var columnWidth: CGFloat { 220 }
    #else
    private static var columnWidth: CGFloat { 178 }
    #endif

    private var query: SettingsQuery { SettingsQuery(navigation.searchQuery) }

    public var body: some View {
        GeometryReader { proxy in
            if proxy.size.width >= 500 {
                HStack(spacing: 0) {
                    categoryColumn.frame(width: Self.columnWidth)
                    Divider()
                    detail
                }
            } else {
                VStack(spacing: 0) {
                    compactBar
                    Divider()
                    detail
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("PreSettingsView")
    }

    // MARK: Categories

    private var filterField: some View {
        SettingsFilterField(query: $navigation.searchQuery, field: searchField)
    }

    private var categoryColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            filterField
                .padding(.horizontal, 10)
                .padding(.top, 10)
                .padding(.bottom, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(categories.enumerated()), id: \.element.id) { index, category in
                        if let group = category.group, index == 0 || categories[index - 1].group != group {
                            Divider()
                                .padding(.vertical, 6)
                                .padding(.horizontal, 6)
                            Text(group)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.paneTertiary)
                                .textCase(.uppercase)
                                .padding(.horizontal, 8)
                                .padding(.bottom, 2)
                        }
                        categoryRow(category)
                    }
                }
                .padding(.horizontal, 8)
            }
            if let file {
                Divider()
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.title)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.paneSecondary)
                    Text(file.path)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.paneTertiary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
                .help(file.fullPath)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
        }
    }

    private func categoryRow(_ category: SettingsCategory) -> some View {
        let isSelected = query.isEmpty && navigation.category == category.id
        let count = query.isEmpty ? 0 : category.matchCount(query)
        return Button {
            navigation.show(category.id)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: category.id.symbolName)
                    .font(.system(size: 13))
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .frame(width: 18)
                Text(category.id.title)
                    #if os(iOS)
                    .font(.body)
                    #else
                    .font(.callout)
                    #endif
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if count > 0 {
                    Text("\(count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.paneSecondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                } else if category.hasProblem {
                    Circle()
                        .fill(.orange)
                        .frame(width: 6, height: 6)
                }
            }
            .padding(.horizontal, 8)
            #if os(iOS)
            .frame(minHeight: 44)
            #else
            .padding(.vertical, 6)
            #endif
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("PreSettingsCategory_\(category.id.title)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var compactBar: some View {
        VStack(spacing: 8) {
            filterField
            if query.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 2) {
                            ForEach(categories) { compactSegment($0) }
                        }
                        .padding(2)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel("Settings category")
                    }
                    .onAppear { proxy.scrollTo(navigation.category) }
                    .onChange(of: navigation.category) { withAnimation { proxy.scrollTo(navigation.category) } }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func compactSegment(_ category: SettingsCategory) -> some View {
        let isSelected = navigation.category == category.id
        return Button {
            navigation.show(category.id)
        } label: {
            Text(category.id.title)
                #if os(iOS)
                .font(.subheadline.weight(.medium))
                .frame(minHeight: 40)
                #else
                .font(.system(size: 12, weight: .medium))
                .frame(height: 24)
                #endif
                .foregroundStyle(isSelected ? .primary : .secondary)
                .padding(.horizontal, 10)
                .background(isSelected ? PaneColors.segmentThumb : .clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Show \(category.id.title) settings")
        .id(category.id)
        .accessibilityIdentifier("PreSettingsCategory_\(category.id.title)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: Detail

    /// The selected category, or every one with a match while filtering.
    private var shown: [SettingsCategoryID] {
        if !query.isEmpty { return categories.filter { $0.matchCount(query) > 0 }.map(\.id) }
        return [categories.first { $0.id == navigation.category }?.id ?? categories.first?.id].compactMap { $0 }
    }

    private var detail: some View {
        ScrollViewReader { proxy in
            let shown = shown
            Group {
                if shown.isEmpty {
                    ContentUnavailableView.search(text: navigation.searchQuery)
                } else {
                    Form {
                        noticeSection
                        ForEach(shown, id: \.self) { category in
                            content(category, query)
                        }
                        #if os(iOS)
                        .listRowBackground(PaneColors.inputBackground)
                        #endif
                    }
                    .formStyle(.grouped)
                    .scrollContentBackground(.hidden)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: navigation.highlightedKey, initial: true) {
                guard let key = navigation.highlightedKey else { return }
                // After the row's category is on screen.
                DispatchQueue.main.async {
                    withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(key, anchor: .center) }
                }
            }
        }
    }

    @ViewBuilder private var noticeSection: some View {
        if let notice {
            Section {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(notice.message)
                            .font(.callout)
                        if let detail = notice.detail {
                            Text(detail)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.paneSecondary)
                                .popupSafeTextSelection()
                        }
                    }
                    Spacer(minLength: 8)
                    if let action = notice.action {
                        Button(action.title, action: action.run)
                            .controlSize(.small)
                            .rowButtonStyle()
                    }
                }
            }
            #if os(iOS)
            .listRowBackground(PaneColors.inputBackground)
            #endif
        }
    }
}

/// The Settings filter. Typing only updates the field; the query, which re-lays out the whole
/// (non-lazy) grouped form, follows once typing pauses, so each keystroke stays instant.
private struct SettingsFilterField<Field: View>: View {
    // No `@State`: the Command Line Tools lack the SwiftUI macro plugin (see the native-editor skill).
    @MainActor
    private final class Draft: ObservableObject {
        @Published var text = ""
        /// Bumped when Settings opens, so the field takes the keys.
        @Published var focusRequest = 0
    }

    @Binding var query: String
    let field: (Binding<String>, Int) -> Field
    @StateObject private var draft = Draft()

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13))
                .foregroundStyle(.paneSecondary)
            field($draft.text, draft.focusRequest)
                #if os(iOS)
                .frame(maxWidth: .infinity, minHeight: 40)
                #else
                .frame(maxWidth: .infinity, minHeight: 22, maxHeight: 22)
                #endif
            if !draft.text.isEmpty {
                Button {
                    draft.text = ""
                    draft.focusRequest += 1
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.paneTertiary)
                        #if os(iOS)
                        .frame(width: 32, height: 40)
                        #endif
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Clear Filter")
                .accessibilityLabel("Clear filter")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .paneInputSurface(cornerRadius: 6)
        .onAppear {
            draft.text = query
            draft.focusRequest += 1
        }
        .onChange(of: query) {
            if query != draft.text { draft.text = query }
        }
        .task(id: draft.text) {
            let text = draft.text
            if !text.isEmpty {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled else { return }
            }
            if query != text { query = text }
        }
    }
}
