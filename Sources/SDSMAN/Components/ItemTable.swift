// SPDX-License-Identifier: GPL-3.0-or-later
import SDSCore
import SwiftUI

enum Tone: Sendable {
    /// The colors of macOS are too light for text on white; in dark mode they are fine.
    private static func readable(_ dark: NSColor, _ light: Int) -> Color {
        let light = NSColor(srgbRed: CGFloat(light >> 16) / 255, green: CGFloat(light >> 8 & 255) / 255, blue: CGFloat(light & 255) / 255, alpha: 1)
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
    }
    static let warningText = readable(.systemOrange, 0xA85400)
    case good, warning, bad

    var color: Color {
        switch self {
        case .good: Self.readable(.systemGreen, 0x1B7A34)
        case .warning: Self.warningText
        case .bad: Self.readable(.systemRed, 0xC4221A)
        }
    }
}

/// One column of a table.
struct Column<Item: Sendable>: Identifiable, Sendable {
    let id: String
    let title: String
    let text: @Sendable (Item) -> String
    var width: CGFloat = 110
    var isMono = false
    var isTrailing = false
    var tone: @Sendable (Item) -> Tone? = { _ in nil }
    var order: @Sendable (Item, Item) -> ComparisonResult

    init(_ id: String, _ title: String, width: CGFloat = 110, mono: Bool = false,
         tone: @escaping @Sendable (Item) -> Tone? = { _ in nil }, text: @escaping @Sendable (Item) -> String?) {
        let text: @Sendable (Item) -> String = { text($0) ?? "" }
        self.id = id
        self.title = title
        self.text = text
        self.width = width
        isMono = mono
        self.tone = tone
        order = { text($0).localizedStandardCompare(text($1)) }
    }

    /// Sorted by a value instead of its text. Items without one come first.
    init<V: Comparable & SendableMetatype>(_ id: String, _ title: String, width: CGFloat = 80, trailing: Bool = false,
                        by value: @escaping @Sendable (Item) -> V?, text: @escaping @Sendable (Item) -> String) {
        self.id = id
        self.title = title
        self.text = text
        self.width = width
        isTrailing = trailing
        order = {
            switch (value($0), value($1)) {
            case (nil, nil): .orderedSame
            case (nil, _): .orderedAscending
            case (_, nil): .orderedDescending
            case let (a?, b?): a < b ? .orderedAscending : a > b ? .orderedDescending : .orderedSame
            }
        }
    }

    static func number(_ id: String, _ title: String, _ value: @escaping @Sendable (Item) -> Int?) -> Column {
        Column(id, title, width: 70, trailing: true, by: value) { Format.number(value($0)) }
    }
    static func bytes(_ id: String, _ title: String, _ value: @escaping @Sendable (Item) -> Int64?) -> Column {
        Column(id, title, trailing: true, by: value) { Format.bytes(value($0)) }
    }
    static func date(_ id: String, _ title: String, _ value: @escaping @Sendable (Item) -> Date?) -> Column {
        Column(id, title, width: 130, by: value) { Format.date(value($0)) }
    }
}

struct ColumnOrder<Item: Sendable>: SortComparator {
    let id: String
    var order = SortOrder.forward
    let forward: @Sendable (Item, Item) -> ComparisonResult

    init(_ column: Column<Item>) {
        id = column.id
        forward = column.order
    }

    func compare(_ a: Item, _ b: Item) -> ComparisonResult { order == .forward ? forward(a, b) : forward(b, a) }
    static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.order == b.order }
    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(order)
    }
}

/// The color of a cell, except in a selected row: there it could not be read.
private struct ToneModifier: ViewModifier {
    let tone: Tone?
    @Environment(\.backgroundProminence) private var prominence
    func body(content: Content) -> some View { content.foregroundStyle(prominence == .increased ? .primary : tone?.color ?? .primary) }
}

/// A sortable list of items. A double click opens one, or shows its properties.
struct ItemTable<Item: Identifiable & Sendable>: View where Item.ID == ItemID {
    let model: AppModel
    /// Where the order and the widths of the columns are kept.
    let name: String
    let items: [Item]
    let columns: [Column<Item>]
    let emptyText: String
    @Binding var selection: Set<ItemID>
    /// Offers the actions in the toolbar and in the menu bar, too.
    var isMain = true
    /// For VoiceOver, when it is not the list that the page is named after.
    var label = ""
    /// Opens an item; without it, a double click runs the action "details".
    var open: ((Item) -> Void)?
    var openTitle = ""
    /// What is dragged for an item.
    var drag: ((Item) -> String?)?
    /// What can be done with some of the items, for the menus and the toolbar.
    var actions: ([Item]) -> [PageAction]

    @State private var sortOrder: [ColumnOrder<Item>] = []
    @SceneStorage private var customization: TableColumnCustomization<Item>

    init(model: AppModel, name: String, items: [Item], columns: [Column<Item>], emptyText: String, selection: Binding<Set<ItemID>>,
         isMain: Bool = true, label: String = "", openTitle: String = "", open: ((Item) -> Void)? = nil, drag: ((Item) -> String?)? = nil, actions: @escaping ([Item]) -> [PageAction] = { _ in [] }) {
        self.model = model
        self.name = name
        self.items = items
        self.columns = columns
        self.emptyText = emptyText
        _selection = selection
        self.isMain = isMain
        self.label = label
        self.drag = drag
        self.openTitle = openTitle
        self.open = open
        self.actions = actions
        _customization = SceneStorage(wrappedValue: TableColumnCustomization(), "columns.\(name)")
    }

    private var selected: [Item] { items.filter { selection.contains($0.id) } }

    var body: some View {
        if isMain { table.pageActions(actions(selected)) } else { table }
    }

    private var table: some View {
        Table(of: Item.self, selection: $selection, sortOrder: $sortOrder, columnCustomization: $customization) {
            TableColumnForEach(columns) { column in
                TableColumn(column.title, sortUsing: ColumnOrder(column)) { item in
                    cell(column, item)
                }
                .width(min: 40, ideal: column.width)
                .alignment(column.isTrailing ? .trailing : .leading)
                .customizationID(column.id)
            }
        } rows: {
            ForEach(sortOrder.isEmpty ? items : items.sorted(using: sortOrder)) { item in
                TableRow(item).itemProvider { drag?(item).map { NSItemProvider(object: $0 as NSString) } }
            }
        }
        .contextMenu(forSelectionType: ItemID.self) { ids in
            if let open, let item = single(ids) {
                Button(openTitle) { open(item) }
            }
            if !ids.isEmpty {
                ActionButtons(actions: actions(items.filter { ids.contains($0.id) }).filter { !$0.isForPage })
                Button(trLabel("ImagesPage", "btnCopy.Text"), systemImage: "document.on.document") {
                    copyText(lines(ids).joined(separator: "\n"))
                }
            }
        } primaryAction: { ids in
            if let open {
                if let item = single(ids) { open(item) }
            } else if !model.isAsking, let details = actions(items.filter { ids.contains($0.id) }).first(where: { $0.id == "details" }), details.isEnabled { details.run() }
        }
        .copyable(lines(selection))
        .accessibilityLabel(label.isEmpty ? model.page.title : label)
        .overlay {
            if items.isEmpty {
                ContentUnavailableView { Text(emptyText).font(.title3).foregroundStyle(.secondary) }.allowsHitTesting(false)
            }
        }
    }

    private func cell(_ column: Column<Item>, _ item: Item) -> some View {
        Text(column.text(item))
            .font(column.isMono ? .body.monospaced() : .body)
            .monospacedDigit()
            .modifier(ToneModifier(tone: column.tone(item)))
            .lineLimit(1)
    }

    private func single(_ ids: Set<ItemID>) -> Item? { ids.count == 1 ? items.first { ids.contains($0.id) } : nil }

    /// For a spreadsheet: the values with tabs between them.
    private func lines(_ ids: Set<ItemID>) -> [String] {
        items.filter { ids.contains($0.id) }.map { item in columns.map { $0.text(item) }.joined(separator: "\t") }
    }
}

extension View {
    /// Offers the actions of a page in the toolbar and in the Actions menu.
    func pageActions(_ actions: [PageAction]) -> some View {
        toolbar { ActionToolbar(actions: actions) }.focusedSceneValue(\.pageActions, actions)
    }
    /// Takes driver packs, and ZIP files with drivers.
    func takesDrivers(_ model: AppModel) -> some View {
        dropDestination(for: URL.self) { files, _ in
            guard model.isAdmin, !model.isAsking, let file = files.first(where: { ["zip", "dtdrvpak"].contains($0.pathExtension.lowercased()) }) else { return false }
            if file.pathExtension.lowercased() == "zip" { model.addDrivers(file: file) } else { model.addDriverPack(file: file) }
            return true
        }
    }
    /// Takes image files that are dropped on a page.
    func takesImages(_ model: AppModel, group: String?) -> some View {
        dropDestination(for: URL.self) { files, _ in
            guard model.isAdmin, !model.isAsking, let file = files.first(where: { ["wim", "esd"].contains($0.pathExtension.lowercased()) }) else { return false }
            model.addImages(to: group, file: file)
            return true
        }
    }
}
