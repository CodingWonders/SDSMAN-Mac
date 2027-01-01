// SPDX-License-Identifier: GPL-3.0-or-later
// Properties of what cannot be edited.
import SDSCore
import SwiftUI

private func P(_ key: String) -> String { trLabel("PendingDevicePropertiesDialog", key) }
private func L(_ key: String) -> String { trLabel("ClientLogsPage", key) }

struct DeviceSheet: View {
    let device: PendingDevice

    var body: some View {
        SheetFrame(title: tr("PendingDevicePropertiesDialog", "RequestProperties.Label", device.requestId.description), button: "", width: 560, height: 480, isReadOnly: true, accept: {}) {
            DialogTabs {
                DialogTab(P("tpGeneral.Text")) {
                    Form {
                        InfoRow(P("lblRequestId.Text"), device.requestId.description)
                        InfoRow(P("lblReportedName.Text"), device.reportedName)
                        InfoRow(P("lblMacAddress.Text"), device.macAddress)
                        InfoRow(P("lblSmbiosGuid.Text"), device.smbiosGuid)
                        InfoRow(P("lblArchitecture.Text"), device.architecture)
                        InfoRow(P("lblIpAddress.Text"), device.ipAddress)
                        InfoRow(P("lblFirstSeen.Text"), Format.date(device.firstSeenUtc))
                        InfoRow(P("lblLastSeen.Text"), Format.date(device.lastSeenUtc))
                    }
                    .sheetForm(scrolls: true)
                }
                DialogTab(P("tpApproval.Text")) {
                    Form {
                        InfoRow(P("lblStatus.Text"), valueText("PendingStatus", device.status))
                        InfoRow(P("lblDecided.Text"), Format.date(device.decidedUtc))
                        InfoRow(P("lblDecidedBy.Text"), device.decidedBy)
                        InfoRow(P("lblMessage.Text"), device.message)
                        InfoRow(P("lblComputerId.Text"), device.computerId?.description)
                    }
                    .sheetForm(scrolls: true)
                }
                DialogTab(allSettingsTitle()) { AllSettings(device) }
            }
        }
    }
}

struct LogEntrySheet: View {
    let entry: ClientLogEntry

    var body: some View {
        SheetFrame(title: tr("ClientLogsPage", "LogEntry.Label", entry.id.description), button: "", width: 560, height: 480, isReadOnly: true, accept: {}) {
            DialogTabs {
                DialogTab(P("tpGeneral.Text")) {
                    Form {
                        InfoRow(L("colTime.HeaderText"), Format.date(entry.timestampUtc))
                        InfoRow(L("colLevel.HeaderText"), valueText("LogLevel", entry.level == "Error" ? "Errors" : entry.level == "Warning" ? "Warnings" : entry.level))
                        InfoRow(L("colComputer.HeaderText"), entry.computerName)
                        InfoRow(L("colMac.HeaderText"), entry.macAddress)
                        InfoRow("IP", entry.ipAddress)
                        InfoRow(L("colPhase.HeaderText"), entry.phase)
                        InfoRow(L("colImage.HeaderText"), entry.imageName)
                        Section(L("colMessage.HeaderText")) { Text(entry.message ?? "").textSelection(.enabled) }
                    }
                    .sheetForm(scrolls: true)
                }
                DialogTab(allSettingsTitle()) { AllSettings(entry) }
            }
        }
    }
}
