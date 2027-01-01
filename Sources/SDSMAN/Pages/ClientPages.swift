// SPDX-License-Identifier: GPL-3.0-or-later
import SDSCore
import SwiftUI

private func C(_ key: String) -> String { trLabel("ComputersPage", key) }
private func P(_ key: String) -> String { trLabel("PendingDevicesPage", key) }
private func L(_ key: String) -> String { trLabel("ClientLogsPage", key) }

struct ComputersPage: View {
    let model: AppModel
    @State private var selection: Set<ItemID> = []
    @State private var search = ""

    private var columns: [Column<Computer>] {
        [Column("name", C("colName.HeaderText"), width: 130) { $0.name },
         Column("description", C("colDescription.HeaderText"), width: 160) { $0.description },
         Column("mac", C("colMac.HeaderText"), width: 150, mono: true) { $0.macAddress },
         Column("arch", C("colArch.HeaderText"), width: 60) { $0.architecture },
         Column("domain", C("colDomain.HeaderText"), width: 130) { computer in
             let domain = computer.domain ?? "", unit = computer.organizationalUnit ?? ""
             let name = computer.joinDomain != true ? tr("ComputersPage", "NoJoin.Label") : domain.isEmpty ? tr("ComputersPage", "Default.Label") : domain
             return name + (unit.isEmpty ? "" : " / " + unit)
         },
         Column("origin", C("colOrigin.HeaderText"), width: 100) { valueText("ComputerOrigin", $0.origin) },
         Column("directory", C("colDirectory.HeaderText"), width: 70, tone: { $0.directorySync == "InSync" ? .good : $0.directorySync == "Failed" ? .bad : nil }) { computer in
             switch computer.directorySync {
             case "InSync": tr("ComputersPage", "Sync.Label")
             case "Failed": [tr("ComputersPage", "Failed.Label"), computer.directoryError].compactMap { $0 }.joined(separator: ": ")
             default: tr("ComputersPage", "N.Label")
             }
         },
         .date("seen", C("colLastSeen.HeaderText")) { $0.lastSeenUtc },
         Column("guid", "SMBIOS GUID", width: 260, mono: true) { $0.smbiosGuid }]
    }

    var body: some View {
        PageContent(model: model, title: Page.computers.title, query: search) { try await $0.computers(search: search) } content: { computers in
            ItemTable(model: model, name: "computers", items: computers, columns: columns, emptyText: tr("ComputersPage", "gridComputers.EmptyText"), selection: $selection, actions: { model.actions(for: $0) })
        }
        .modifier(ServerSearch(text: $search, prompt: C("NameMAC.Label")))
    }
}

struct PendingDevicesPage: View {
    let model: AppModel
    @State private var selection: Set<ItemID> = []
    @State private var status = "Pending"

    private var columns: [Column<PendingDevice>] {
        [Column("request", P("colRequest.HeaderText"), width: 70) { $0.requestId.description },
         Column("mac", P("colMac.HeaderText"), width: 150, mono: true) { $0.macAddress },
         Column("status", P("colStatus.HeaderText"), width: 80, tone: { $0.status == "Approved" ? .good : $0.status == "Rejected" ? .bad : .warning }) {
             valueText("PendingStatus", $0.status)
         },
         Column("reported", P("colReportedName.HeaderText")) { $0.reportedName },
         Column("ip", "IP") { $0.ipAddress },
         Column("arch", P("colArch.HeaderText"), width: 60) { $0.architecture },
         .date("first", P("colFirstSeen.HeaderText")) { $0.firstSeenUtc },
         .date("last", P("colLastSeen.HeaderText")) { $0.lastSeenUtc },
         Column("decided", P("colDecided.HeaderText"), width: 160, by: { $0.decidedUtc }) { device in
             guard device.decidedUtc != nil else { return "" }
             let message = device.message ?? ""
             return tr("PendingDevicesPage", "By.Label", Format.date(device.decidedUtc), device.decidedBy ?? "", message.isEmpty ? "" : " - " + message)
         },
         Column("guid", "SMBIOS GUID", width: 260, mono: true) { $0.smbiosGuid }]
    }

    var body: some View {
        PageContent(model: model, title: Page.pending.title, query: status) { try await $0.pendingDevices(status: status) } content: { devices in
            ItemTable(model: model, name: "pending", items: devices, columns: columns, emptyText: tr("PendingDevicesPage", "gridDevices.EmptyText"), selection: $selection, actions: { model.actions(for: $0, shown: status) })
        }
        .bar {
            FilterBar {
                Picker(P("lblStatus.Text"), selection: $status) {
                    Text(P("All.Label")).tag("")
                    ForEach(["Pending", "Approved", "Rejected"], id: \.self) { Text(valueText("PendingStatus", $0)).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
        }
    }
}

struct ClientLogsPage: View {
    let model: AppModel
    @State private var selection: Set<ItemID> = []
    /// What was asked last; the fields apply with Return, the others at once.
    @State private var query = Session.LogQuery()
    @State private var computer = ""
    @State private var mac = ""

    private var columns: [Column<ClientLogEntry>] {
        [.date("time", L("colTime.HeaderText")) { $0.timestampUtc },
         Column("level", L("colLevel.HeaderText"), width: 80, tone: { $0.level?.hasPrefix("Error") == true ? .bad : $0.level?.hasPrefix("Warning") == true ? .warning : nil }) {
             valueText("LogLevel", $0.level == "Error" ? "Errors" : $0.level == "Warning" ? "Warnings" : $0.level)
         },
         Column("computer", L("colComputer.HeaderText")) { $0.computerName },
         Column("message", L("colMessage.HeaderText"), width: 300) { $0.message },
         Column("phase", L("colPhase.HeaderText"), width: 90) { $0.phase },
         Column("image", L("colImage.HeaderText")) { $0.imageName },
         Column("mac", L("colMac.HeaderText"), width: 150, mono: true) { $0.macAddress },
         Column("ip", "IP") { $0.ipAddress }]
    }

    var body: some View {
        PageContent(model: model, title: Page.clientLogs.title, query: query) { try await $0.clientLogs(query) } content: { entries in
            ItemTable(model: model, name: "clientLogs", items: entries, columns: columns, emptyText: tr("ClientLogsPage", "gridLogs.EmptyText"), selection: $selection, actions: { model.actions(for: $0) })
        }
        .bar {
            FilterBar {
                DayFilter(title: L("From.Label"), day: $query.from)
                DayFilter(title: L("To.Label"), day: $query.to)
                Picker(L("colLevel.HeaderText"), selection: $query.level) {
                    Text(L("Any.Label")).tag("")
                    Divider()
                    ForEach(["Errors", "Warnings", "Info"], id: \.self) { Text(valueText("LogLevel", $0)).tag($0) }
                }
                .fixedSize()
                TextField(L("colComputer.HeaderText"), text: $computer, prompt: Text(L("colComputer.HeaderText"))).frame(width: 120)
                TextField(L("MACAddress.Label"), text: $mac, prompt: Text(L("MACAddress.Label"))).frame(width: 130)
                Picker(L("MaxEntries.Label"), selection: $query.count) {
                    ForEach([100, 200, 500, 1000, 5000, 10000], id: \.self) { Text($0.formatted()).tag($0) }
                }
                .fixedSize()
            }
            .onSubmit {
                query.computer = computer
                query.mac = mac
            }
            .onChange(of: computer) { if computer.isEmpty { query.computer = "" } }
            .onChange(of: mac) { if mac.isEmpty { query.mac = "" } }
        }
    }
}

/// A day, or none.
private struct DayFilter: View {
    let title: String
    @Binding var day: Date?

    var body: some View {
        HStack(spacing: 6) {
            Toggle(title, isOn: Binding { day != nil } set: { day = $0 ? .now : nil }).toggleStyle(.checkbox)
            if let shown = day {
                DatePicker(title, selection: Binding { shown } set: { day = $0 }, displayedComponents: .date).labelsHidden()
            }
        }
        .fixedSize()
    }
}
