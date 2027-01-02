import EditorCore
import SwiftUI

/// What a Customize sheet changes: the title bar, the headers of one kind of entry, or empty panes.
public enum HeaderCustomization: Identifiable, Hashable {
    case toolbar
    case paneHeader(SmartEntry.Kind?, isPopup: Bool)
    case emptyPane

    public var id: Self { self }

    public static let toolbarTitle = "Customize Toolbar"
    public static let paneHeaderTitle = "Customize Header"
    public static let emptyPaneTitle = "Customize Empty Pane"
    public static let symbolName = "slider.horizontal.3"
}

/// The Customize sheets: a switch for each item, and dragging to reorder.
/// Changes apply at once.
public struct HeaderCustomizationSheet: View {
    let customization: HeaderCustomization
    let settings: ResolvedSettings
    /// Writes a global setting; nil resets it.
    let set: (String, SettingValue?) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.iconPack) private var iconPack

    public init(_ customization: HeaderCustomization, settings: ResolvedSettings, set: @escaping (String, SettingValue?) -> Void) {
        self.customization = customization
        self.settings = settings
        self.set = set
    }

    public var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            Text(title).font(.headline).padding(.top, 16)
            form.formStyle(.grouped)
            HStack {
                restoreButton
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding([.horizontal, .bottom], 20)
            .padding(.top, 8)
        }
        .frame(width: 460, height: height)
        .onExitCommand { dismiss() }
        .accessibilityIdentifier("PreCustomizeHeaderSheet")
        #else
        NavigationStack {
            form
                .scrollContentBackground(.hidden)
                .background(PaneColors.canvasBackground)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { restoreButton }
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
        }
        .accessibilityIdentifier("PreCustomizeHeaderSheet")
        #endif
    }

    private var title: String {
        switch customization {
        case .toolbar: HeaderCustomization.toolbarTitle
        case .paneHeader: HeaderCustomization.paneHeaderTitle
        case .emptyPane: HeaderCustomization.emptyPaneTitle
        }
    }

    private var form: some View {
        Form {
            switch customization {
            case .toolbar:
                Section {
                    VStack(spacing: 0) {
                        #if os(macOS)
                        fixedRow(TitlebarItem.sidebarToggle)
                        #endif
                        toolbarRows
                    }
                } footer: {
                    footer("Drag items to reorder them or move them before or after the input box. Items that don’t fit a narrow window are left out until there is room.")
                }
                .listRowBackground(PaneColors.cardBackground)
            case .paneHeader(_, let isPopup):
                let controls = paneControls
                Section {
                    VStack(spacing: 0) {
                        if !isPopup { fixedRow(PaneHeaderItem.backForward) }
                        if controls.count == 1 { fixedRow(controls[0]) } else { rows(controls) }
                        fixedRow(isPopup ? PaneHeaderItem.expand : .minimize)
                    }
                } footer: {
                    footer((controls.count > 1 ? "Drag to reorder. " : "")
                        + "Applies to every pane and popup with the same controls. A control appears only when it has something to show.")
                }
                .listRowBackground(PaneColors.cardBackground)
            case .emptyPane:
                Section {
                    rows(settings.headerOrder(EmptyPaneShortcut.self).filter(EmptyPaneShortcut.available.contains))
                } header: {
                    Text("Shortcuts")
                } footer: {
                    footer("Drag to reorder. Pinned folders follow the shortcuts.")
                }
                .listRowBackground(PaneColors.cardBackground)
                Section {
                    Picker("Columns", selection: Binding(
                        get: { columns },
                        set: { set(Self.columnsKey, $0 == EmptyPaneShortcut.defaultColumns ? nil : .int($0)) }
                    )) {
                        ForEach(Array(EmptyPaneShortcut.columnRange), id: \.self) { Text("\($0)").tag($0) }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("PreCustomize-columns")
                } footer: {
                    footer("Narrow panes use fewer columns. Applies to every empty pane and New Popup.")
                }
                .listRowBackground(PaneColors.cardBackground)
            }
        }
    }

    private func footer(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.paneSecondary)
    }

    #if os(macOS)
    private static let iconSize: CGFloat = 13
    #else
    private static let iconSize: CGFloat = 17
    #endif
    private static let columnsKey = SettingKey<Int>.emptyPaneShortcutColumns.rawValue

    private var columns: Int { EmptyPaneShortcut.clampedColumns(settings.int(for: .emptyPaneShortcutColumns)) }

    // MARK: Rows

    private var customizableTitlebarItems: [TitlebarItem] {
        settings.headerOrder(TitlebarItem.self).filter(TitlebarItem.customizable.contains)
    }

    private var toolbarRows: some View {
        let items = customizableTitlebarItems
        return SortableRows(ids: items, title: \.title, isMovable: { $0 != .inputBox }) { item, target in
            var moved = items.filter { $0 != item }
            moved.insert(item, at: target.flatMap(moved.firstIndex(of:)) ?? moved.endIndex)
            save(HeaderItems.arranging(moved, in: settings.headerOrder(TitlebarItem.self)))
        } label: { item in
            if item == .inputBox {
                inputBoxDivider
            } else {
                label(item)
            }
        } trailing: { item in
            if item != .inputBox {
                toggle(item)
            }
        }
    }

    private var inputBoxDivider: some View {
        HStack(spacing: 10) {
            Rectangle()
                .fill(PaneColors.separator)
                .frame(height: 1)
            HStack(spacing: 5) {
                Image(systemName: TitlebarItem.inputBox.symbolName)
                    .font(.caption.weight(.medium))
                Text(TitlebarItem.inputBox.title)
                    .font(.caption.weight(.medium))
            }
            .foregroundStyle(.paneSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .background(PaneColors.canvasBackground, in: Capsule())
            .overlay(Capsule().strokeBorder(PaneColors.separator, lineWidth: 0.5))
            Rectangle()
                .fill(PaneColors.separator)
                .frame(height: 1)
        }
        .accessibilityIdentifier("PreCustomize-inputBox")
    }

    private var paneControls: [PaneHeaderItem] {
        guard case .paneHeader(let kind, _) = customization else { return [] }
        let controls = PaneHeaderItem.controls(for: kind)
        return settings.headerOrder(PaneHeaderItem.self).filter(controls.contains)
    }

    private func rows<Item: HeaderItem & HeaderItemSymbol>(_ items: [Item]) -> some View {
        SortableRows(ids: items, title: \.title) { item, target in
            var moved = items.filter { $0 != item }
            moved.insert(item, at: target.flatMap(moved.firstIndex(of:)) ?? moved.endIndex)
            save(HeaderItems.arranging(moved, in: settings.headerOrder(Item.self)))
        } label: { item in
            label(item)
        } trailing: { item in
            toggle(item)
        }
    }

    /// A control that always has the same place, lined up with the movable ones.
    private func fixedRow<Item: HeaderItem & HeaderItemSymbol>(_ item: Item) -> some View {
        HStack(spacing: 8) {
            #if os(macOS)
            SortableRowHandle().hidden()
            #endif
            label(item)
            Spacer(minLength: 0)
            toggle(item)
            #if os(iOS)
            SortableRowHandle().hidden()
            #endif
        }
        .frame(height: SortableRowMetrics.height)
        .padding(.horizontal, SortableRowMetrics.inset)
    }

    @ViewBuilder private func label<Item: HeaderItem & HeaderItemSymbol>(_ item: Item) -> some View {
        IconGlyphView(glyph: item.glyph(in: iconPack), size: Self.iconSize)
            .foregroundStyle(.paneSecondary)
            .frame(width: 22)
        Text(item.title).lineLimit(1)
        if let condition = item.condition {
            Text(condition)
                .font(.caption)
                .foregroundStyle(.paneSecondary)
                .lineLimit(1)
        }
    }

    private func toggle<Item: HeaderItem>(_ item: Item) -> some View {
        Toggle("Show \(item.title)", isOn: Binding(
            get: { settings.shows(item) },
            set: { isShown in
                var hidden = hiddenItems(Item.self)
                if isShown { hidden.remove(item) } else { hidden.insert(item) }
                save(hidden: hidden)
            }
        ))
        .labelsHidden()
        .toggleStyle(.switch)
        #if os(macOS)
        .controlSize(.mini)
        #endif
        .accessibilityIdentifier("PreCustomize-\(item.rawValue)")
    }

    // MARK: Saving

    private func hiddenItems<Item: HeaderItem>(_: Item.Type) -> Set<Item> {
        Set(Item.defaultOrder.filter { !settings.shows($0) })
    }

    private func save<Item: HeaderItem>(_ order: [Item]) {
        set(Item.orderKey.rawValue, order == Item.defaultOrder ? nil : .array(order.map { .string($0.rawValue) }))
    }

    private func save<Item: HeaderItem>(hidden: Set<Item>) {
        set(Item.hiddenKey.rawValue, hidden == Set(Item.defaultHidden) ? nil
            : .array(Item.defaultOrder.filter(hidden.contains).map { .string($0.rawValue) }))
    }

    private var restoreButton: some View {
        Button("Restore Defaults") {
            switch customization {
            case .toolbar: restore(TitlebarItem.defaultOrder)
            case .paneHeader: restore(paneItems)
            case .emptyPane:
                restore(EmptyPaneShortcut.available)
                set(Self.columnsKey, nil)
            }
        }
        .disabled(isDefault)
    }

    private var isDefault: Bool {
        switch customization {
        case .toolbar: isDefault(TitlebarItem.defaultOrder)
        case .paneHeader: isDefault(paneItems)
        case .emptyPane: isDefault(EmptyPaneShortcut.available) && columns == EmptyPaneShortcut.defaultColumns
        }
    }

    /// The controls this sheet lists, in their default order.
    private var paneItems: [PaneHeaderItem] {
        guard case .paneHeader(let kind, let isPopup) = customization else { return [] }
        return (isPopup ? [] : [.backForward]) + PaneHeaderItem.controls(for: kind) + [isPopup ? .expand : .minimize]
    }

    private func isDefault<Item: HeaderItem>(_ items: [Item]) -> Bool {
        settings.headerOrder(Item.self).filter(items.contains) == items
            && items.allSatisfy { settings.shows($0) != Item.defaultHidden.contains($0) }
    }

    /// Resets only `items`, so other panes keep their choices.
    private func restore<Item: HeaderItem>(_ items: [Item]) {
        let hidden = hiddenItems(Item.self).subtracting(items).union(Item.defaultHidden.filter(items.contains))
        let order = HeaderItems.arranging(items, in: settings.headerOrder(Item.self))
        save(hidden: hidden)
        save(order)
    }

    #if os(macOS)
    private var height: CGFloat {
        switch customization {
        case .toolbar: 688
        case .paneHeader: 210 + CGFloat(paneItems.count) * SortableRowMetrics.height
        case .emptyPane: 288 + CGFloat(EmptyPaneShortcut.available.count) * SortableRowMetrics.height
        }
    }
    #endif
}

private protocol HeaderItemSymbol {
    func glyph(in iconPack: any IconPack) -> IconGlyph
}

extension EmptyPaneShortcut: HeaderItemSymbol {}

extension TitlebarItem: HeaderItemSymbol {
    func glyph(in _: any IconPack) -> IconGlyph { .sfSymbol(symbolName) }

    var symbolName: String {
        switch self {
        case .sidebarToggle: "sidebar.leading"
        case .branch: "arrow.triangle.branch"
        case .updateFromBase: "arrow.down.circle"
        case .changes: "plusminus"
        case .host: "server.rack"
        case .pullRequest: "arrow.triangle.pull"
        case .inputBox: "magnifyingglass"
        case .activity: "waveform.path.ecg"
        case .problems: "exclamationmark.triangle"
        case .runTask: "play"
        case .newChat: "bubble.left.and.text.bubble.right"
        case .newTerminal: "terminal"
        case .layoutMenu: "rectangle.split.2x2"
        case .splitRight: "rectangle.split.2x1"
        case .splitBelow: "rectangle.split.1x2"
        case .newPopup: SmartEntry.Kind.popupLauncher.symbolName
        }
    }
}

extension PaneHeaderItem: HeaderItemSymbol {
    func glyph(in _: any IconPack) -> IconGlyph { .sfSymbol(symbolName) }

    var symbolName: String {
        switch self {
        case .backForward: "chevron.left"
        case .fileModes: "doc.text"
        case .reviewComments: "text.bubble"
        case .diffOutline, .chatOutline: "list.bullet"
        case .explorerView: "rectangle.split.3x1"
        case .newFile: "doc.badge.plus"
        case .newFolder: "folder.badge.plus"
        case .chatLocation: "server.rack"
        case .chatBackgroundTasks: "gearshape.2"
        case .chatUsage: "gauge.with.dots.needle.50percent"
        case .changedFiles: "plusminus"
        case .terminalRerun: "arrow.clockwise"
        case .taskRun: "play"
        case .taskProblems: "exclamationmark.triangle"
        case .taskEdit, .settingsControls, .findControls, .tasksEditorControls: "slider.horizontal.3"
        case .minimize: "minus"
        case .expand: "arrow.up.left.and.arrow.down.right"
        }
    }
}
