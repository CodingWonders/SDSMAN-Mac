// SPDX-License-Identifier: GPL-3.0-or-later
import SDSCore
import SwiftUI

private func D(_ key: String) -> String { trLabel("DriversPage", key) }
private func P(_ key: String) -> String { trLabel("DriverGroupsPage", key) }

private func packageColumns(all: Bool) -> [Column<DriverPackage>] {
    var columns: [Column<DriverPackage>] = [
        Column("name", D("colName.HeaderText"), width: 200) { $0.displayName },
        Column("inf", "INF") { $0.infName },
        Column("class", D("colClass.HeaderText"), width: 90) { $0.className },
        Column("provider", D("colProvider.HeaderText")) { $0.provider },
        Column("version", D("colVersion.HeaderText"), width: 150) { package in
            let day = Format.day(package.driverDate)
            return (package.version ?? "") + (day.isEmpty ? "" : " (\(day))")
        },
        Column("arch", D("colArch.HeaderText"), width: 60) { $0.architecture },
        .bytes("size", D("colSize.HeaderText")) { $0.sizeBytes },
        Column("state", D("colState.HeaderText"), width: 150, tone: { $0.enabled == true && $0.signed == true ? nil : .warning }) { package in
            Format.list([tr("DriversPage", package.enabled == true ? "Enabled.Label" : "Disabled.Label"),
                         tr("DriversPage", package.signed == true ? "Signed.Label" : "Unsigned.Label"),
                         package.bootCritical == true ? tr("DriversPage", "BootCritical.Label") : ""])
        },
        Column("folder", D("colFolder.HeaderText"), width: 180, mono: true) { $0.folderName },
    ]
    if all {
        columns.insert(.number("ids", D("colHardwareIds.HeaderText")) { $0.hardwareIdCount ?? $0.hardwareIds?.count }, at: 6)
        columns.insert(Column("groups", D("colGroups.HeaderText"), width: 140) { Format.list($0.groups) }, at: 8)
    }
    return columns
}

struct DriversPage: View {
    let model: AppModel
    @State private var selection: Set<ItemID> = []
    @State private var query = Session.DriverQuery()
    @State private var typedClass = ""

    var body: some View {
        PageContent(model: model, title: Page.driverPackages.title, query: query) { try await $0.drivers(query) } content: { packages in
            ItemTable(model: model, name: "drivers", items: packages, columns: packageColumns(all: true), emptyText: tr("DriversPage", "gridDrivers.EmptyText"), selection: $selection,
                      drag: { model.dragText($0) }, actions: { model.actions(for: $0) })
                .takesDrivers(model)
        }
        .bar {
            FilterBar {
                filter("lblArchitecture.Text", $query.architecture, ["x86", "amd64", "arm64"].map { ($0, $0) })
                filter("lblDriverGroup.Text", $query.group, model.driverGroups.map { ($0.name, $0.name) })
                filter("lblEnabled.Text", $query.enabled, [("true", D("Enabled.Label")), ("false", D("Disabled.Label"))])
                TextField(D("lblClass.Text"), text: $typedClass, prompt: Text("\(D("lblClass.Text")) (\(tr("DriversPage", "NetSCSIAdapter.Message")))"))
                    .frame(width: 190)
                    .onSubmit { query.className = typedClass }
                    .onChange(of: typedClass) { if typedClass.isEmpty { query.className = "" } }
            }
        }
        .modifier(ServerSearch(text: $query.search, prompt: D("NameProviderHardwareId.Label")))
    }

    private func filter(_ title: String, _ value: Binding<String>, _ choices: [(String, String)]) -> some View {
        Picker(D(title), selection: value) {
            Text(D("Any.Label")).tag("")
            Divider()
            ForEach(choices, id: \.0) { Text($0.1).tag($0.0) }
        }
        .fixedSize()
    }
}

struct DriverGroupsPage: View {
    let model: AppModel
    @State private var selection: Set<ItemID> = []

    private var columns: [Column<DriverGroup>] {
        [Column("name", P("colName.HeaderText"), width: 160) { $0.name },
         Column("description", P("colDescription.HeaderText"), width: 180) { $0.description },
         Column("enabled", P("colEnabled.HeaderText"), width: 80, tone: { $0.enabled == true ? .good : .warning }) {
             tr("DriverGroupsPage", $0.enabled == true ? "colEnabled.HeaderText" : "Disabled.Label")
         },
         Column("applicability", P("colApplicability.HeaderText"), width: 100) { valueText("DriverApplicability", $0.applicability) },
         Column("filters", P("colFilters.HeaderText"), width: 240) { Format.filters($0.filters) },
         .number("packages", P("colPackages.HeaderText")) { $0.packageCount },
         .date("created", P("colCreated.HeaderText")) { $0.createdUtc }]
    }

    var body: some View {
        PageContent(model: model, title: Page.driverGroups.title) { try await $0.driverGroups() } content: { groups in
            ItemTable(model: model, name: "driverGroups", items: groups, columns: columns, emptyText: tr("DriverGroupsPage", "gridGroups.EmptyText"),
                      selection: $selection, openTitle: P("btnPackages.Text"), open: { model.page = .driverGroup($0.name) }, actions: { model.actions(for: $0) })
        }
    }
}

struct DriverGroupPage: View {
    let model: AppModel
    let name: String
    @State private var selection: Set<ItemID> = []

    var body: some View {
        PageContent(model: model, title: name, subtitle: { _ in about }) { try await $0.packages(in: name) } content: { packages in
            ItemTable(model: model, name: "groupPackages", items: packages, columns: packageColumns(all: false),
                      emptyText: tr("DriverGroupPage", "gridPackages.EmptyText"), selection: $selection,
                      drag: { model.dragText($0) }, actions: { model.actions(for: $0, in: name) })
        }
    }

    private var about: String {
        guard let group = model.driverGroups.first(where: { $0.name == name }) else { return "" }
        return [group.description ?? "", tr("DriverGroupPage", group.enabled == true ? "Enabled.Label" : "Disabled.Label"),
                tr("DriverGroupPage", group.applicability == "All" ? "AllPackages.Label" : "MatchingPackages.Label"),
                "\(P("colFilters.HeaderText")): \(Format.filters(group.filters))"].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
