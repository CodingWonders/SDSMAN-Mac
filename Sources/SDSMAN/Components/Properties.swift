// SPDX-License-Identifier: GPL-3.0-or-later
// What the property dialogs have in common.
import AppKit
import SDSCore
import SwiftUI

/// A value that is only shown. Nothing when there is none.
struct InfoRow: View {
    let title: String, value: String?
    init(_ title: String, _ value: String?) { (self.title, self.value) = (title, value) }

    var body: some View {
        if let value, !value.isEmpty { LabeledContent(title) { Text(value).textSelection(.enabled) } }
    }
}

/// The last tab of the property dialogs: everything about the item, under the names that the server uses.
struct AllSettings: View {
    private let item: RawItem
    init(_ item: some Encodable) { self.item = RawItem(item) }

    var body: some View {
        Form {
            Section {
                ForEach(item.values, id: \.name) { InfoRow($0.name, $0.text) }
            } footer: {
                HStack {
                    Spacer()
                    Button(trLabel("JobPropertiesDialog", "btnCopyJson.Text"), systemImage: "document.on.document") { copyText(item.json) }
                }
            }
        }
        .sheetForm(scrolls: true)
    }
}

@MainActor func copyText(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

struct DialogTab {
    let title: String, content: AnyView
    init(_ title: String, @ViewBuilder content: () -> some View) { (self.title, self.content) = (title, AnyView(content())) }
}

@resultBuilder enum DialogTabBuilder {
    static func buildBlock(_ tabs: DialogTab...) -> [DialogTab] { tabs }
}

/// Each tab is as wide as its title needs. In a segmented picker, all are as wide as the longest one.
private struct TabBar: NSViewRepresentable {
    let titles: [String]
    @Binding var shown: Int

    func makeNSView(context: Context) -> NSSegmentedControl {
        let bar = NSSegmentedControl(labels: titles, trackingMode: .selectOne, target: context.coordinator, action: #selector(Coordinator.choose))
        bar.segmentDistribution = .fit
        return bar
    }
    func updateNSView(_ bar: NSSegmentedControl, context: Context) {
        context.coordinator.choice = $shown
        for (index, title) in titles.enumerated() where bar.label(forSegment: index) != title { bar.setLabel(title, forSegment: index) }
        if bar.selectedSegment != shown { bar.selectedSegment = shown }
    }
    func makeCoordinator() -> Coordinator { Coordinator(choice: $shown) }

    @MainActor final class Coordinator: NSObject {
        var choice: Binding<Int>
        init(choice: Binding<Int>) { self.choice = choice }
        @objc func choose(_ bar: NSSegmentedControl) { choice.wrappedValue = bar.selectedSegment }
    }
}

/// The tabs of a dialog. Those of TabView cut their titles off in a sheet. What the user edits belongs to the dialog, not to a tab.
struct DialogTabs: View {
    private let tabs: [DialogTab]
    @State private var shown: Int

    init(shown: Int = 0, @DialogTabBuilder tabs: () -> [DialogTab]) {
        self.tabs = tabs()
        _shown = State(initialValue: shown)
    }

    var body: some View {
        VStack(spacing: 0) {
            TabBar(titles: tabs.map(\.title), shown: $shown).fixedSize().padding(.top, 12)
            tabs[shown].content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .id(shown)
        }
    }
}

func allSettingsTitle() -> String { trLabel("JobPropertiesDialog", "tpAllSettings.Text") }
func yesNo(_ value: Bool?) -> String { trLabel("DriverPackagePropertiesDialog", value == true ? "Yes.Label" : "No.Label") }
