// SPDX-License-Identifier: GPL-3.0-or-later
import SDSCore
import SwiftUI

private func S(_ key: String) -> String { trLabel("SettingsPage", key) }

/// The settings of the server, not those of this program. What is edited waits in the model until it is saved,
/// so other pages can be shown meanwhile, and changes of others still come in for the rest.
struct ServerSettingsPage: View {
    let model: AppModel

    private struct Data { var settings: ServerSettings, unattend: [String: Bool], console: Bool? }
    private static let architectures = ["amd64", "x86", "arm64"]
    static let numbers = ["pendingPollIntervalSeconds": "PendingPollIntervalS.Label", "pendingMaxRetries": "PendingMaxRetries.Label", "pendingRecordRetentionDays": "KeepDecidedRecordsDays.Label",
                          "clientLogRetentionDays": "RetentionDays.Label", "multicastPortStart": "FirstUDPPort.Label", "multicastPortEnd": "LastUDPPort.Label",
                          "multicastSlowClientThresholdKbps": "SlowClientThresholdKBps0.Message", "multicastMaxRateKbps": "FastestStreamRateKBps0.Message", "multicastTimeToLive": "TimeLive1LocalSubnet.Message"]

    private var actions: [PageAction] {
        guard model.isAdmin else { return [] }
        let hasEdits = !model.settingsEdits.isEmpty
        return [PageAction(id: "save", title: S("btnSave.Text"), symbol: "checkmark", shortcut: .init("s"), isEnabled: hasEdits, isInToolbar: true, isForPage: true, run: model.saveSettings),
                PageAction(id: "discard", title: S("btnReload.Text"), symbol: "arrow.uturn.backward", isEnabled: hasEdits, isInToolbar: true, isForPage: true) { model.settingsEdits = [:] }]
    }

    var body: some View {
        PageContent(model: model, title: Page.settings.title, subtitle: { _ in model.settingsEdits.isEmpty ? "" : tr("LinuxShell", "Unsaved.Label") }) { session in
            let settings = try await session.settings()
            var unattend: [String: Bool] = [:]
            for architecture in Self.architectures { unattend[architecture] = try await session.hasClientUnattend(architecture) }
            return Data(settings: settings, unattend: unattend, console: settings.flag("webConsoleEnabled") ? await session.webConsoleAnswers() : nil)
        } content: { data in
            let s = data.settings
            Form {
                Section(S("tpClientResponse.Text")) {
                    choice(s, "responsePolicy", "ResponsePolicy.Label", "ResponsePolicy", ["RespondToNone", "KnownOnly", "All"])
                    flag(s, "requireApprovalForUnknown", "RequireApprovalUnknownClients.Label")
                    number(s, "pendingPollIntervalSeconds")
                    number(s, "pendingMaxRetries")
                    number(s, "pendingRecordRetentionDays")
                    text(s, "pendingMessage", "PendingMessage.Label")
                }
                Section(S("tpNaming.Text")) {
                    text(s, "namingPolicy", "NamingPolicyFirstLastUsername.Message")
                    choice(s, "accountLocation", "ComputerAccountLocation.Label", "AccountLocation", ["ServerDomain", "UserDomain", "UserOrganizationalUnit", "Specific"])
                    text(s, "domain", "Domain.Label")
                    text(s, "organizationalUnit", "OUSpecific.Label")
                    flag(s, "joinDomain", "JoinClientsDomain.Label")
                    choice(s, "defaultJoinRights", "DefaultJoinRights.Label", "JoinRights", ["JoinOnly", "Full"])
                    text(s, "defaultJoinUser", "DefaultJoinUser.Label")
                    text(s, "defaultBootProgram", "DefaultBootProgram.Label")
                }
                Section(S("tpLogging.Text")) {
                    flag(s, "clientLoggingEnabled", "ClientLoggingEnabled.Label")
                    choice(s, "clientLoggingLevel", "Level.Label", "LogLevel", ["None", "Errors", "Warnings", "Info"])
                    number(s, "clientLogRetentionDays")
                }
                Section(S("tpMulticast.Text")) {
                    text(s, "multicastAddressStart", "FirstAddress.Label")
                    text(s, "multicastAddressEnd", "LastAddress.Label")
                    number(s, "multicastPortStart")
                    number(s, "multicastPortEnd")
                    choice(s, "multicastTransferMode", "TransferMode.Label", "TransferMode", ["SingleSession", "TwoStreams", "ThreeStreams"])
                    number(s, "multicastSlowClientThresholdKbps")
                    number(s, "multicastMaxRateKbps")
                    number(s, "multicastTimeToLive")
                    flag(s, "multicastFallbackToUnicast", "FallBackUnicast.Label")
                }
                if s.has("webConsoleEnabled") { console(data) }
                unattend(data.unattend)
            }
            .formStyle(.grouped)
            .pageActions(actions)
        }
    }

    private func console(_ data: Data) -> some View {
        Section {
            flag(data.settings, "webConsoleEnabled", "WebConsoleEnabled.Label")
            LabeledContent(data.console == nil ? S("WebConsoleOff.Label") : data.console == true ? S("WebConsoleOn.Label") : S("WebConsoleNoAnswer.Message")) {
                if data.console != nil, let address = model.session?.webConsole { Link(address.absoluteString, destination: address) }
            }
        } header: { Text(S("tpWebConsole.Text")) } footer: { Text(tr("SettingsPage", "lblWebConsoleNote.Text")).foregroundStyle(.secondary) }
    }

    private func unattend(_ files: [String: Bool]) -> some View {
        Section {
            ForEach(Self.architectures, id: \.self) { architecture in
                let isThere = files[architecture] == true
                let state = isThere ? S("ServerHasClientUnattend.Message") : S("NoClientUnattendArchitecture.Message")
                if model.isAdmin {
                    FileRow(title: architecture, text: state, types: ["xml"], button: S("btnEditUnattend.Text"), remove: isThere ? { remove(architecture) } : nil) { set($0, architecture) }
                } else { LabeledContent(architecture, value: state) }
            }
        } header: { Text(S("tpUnattend.Text")) } footer: { Text(tr("SettingsPage", "lblUnattendHint.Text")).foregroundStyle(.secondary) }
    }

    private func set(_ file: URL, _ architecture: String) {
        do {
            let xml = try Input.unattend(at: file)
            model.ask(S("tpUnattend.Text"), tr("SettingsPage", "UseAsClientUnattend.Message", file.lastPathComponent, architecture), button: trLabel("ImageGroupEditDialog", "Save.Label")) {
                model.perform(S("tpUnattend.Text")) { session, _ in
                    try await session.setClientUnattend(xml, for: architecture)
                    model.notify(tr("SettingsPage", "ClientUnattendSet.Message", architecture, file.lastPathComponent))
                }
            }
        } catch { model.problem = error.localizedDescription }
    }
    private func remove(_ architecture: String) {
        model.ask(S("tpUnattend.Text"), tr("SettingsPage", "RemoveClientUnattend.Question", architecture), button: S("btnRemoveUnattend.Text"), isDestructive: true) {
            model.perform(S("tpUnattend.Text")) { session, _ in
                try await session.setClientUnattend(nil, for: architecture)
                model.notify(tr("SettingsPage", "ClientUnattendRemoved.Message", architecture))
            }
        }
    }

    // MARK: Fields

    private func edited(_ settings: ServerSettings, _ name: String) -> Binding<String> {
        Binding { model.settingsEdits[name]?.text ?? settings.text(name) } set: { value in
            guard value != (model.settingsEdits[name]?.text ?? settings.text(name)) else { return }
            model.settingsEdits[name] = value == settings.text(name) ? nil : .string(value)
        }
    }
    @ViewBuilder private func text(_ settings: ServerSettings, _ name: String, _ key: String) -> some View {
        if model.isAdmin { TextField(S(key), text: edited(settings, name)) } else {
            LabeledContent(S(key)) { Text(settings.has(name) ? settings.text(name) : "—").textSelection(.enabled) }
        }
    }
    private func number(_ settings: ServerSettings, _ name: String) -> some View { text(settings, name, Self.numbers[name] ?? "") }
    private func choice(_ settings: ServerSettings, _ name: String, _ key: String, _ kind: String, _ values: [String]) -> some View {
        ValuePicker(title: S(key), kind: kind, values: values, empty: settings.has(name) ? nil : "—", selection: edited(settings, name)).disabled(!model.isAdmin)
    }
    private func flag(_ settings: ServerSettings, _ name: String, _ key: String) -> some View {
        Toggle(S(key), isOn: Binding { model.settingsEdits[name].map { $0 == .bool(true) } ?? settings.flag(name) } set: { value in
            model.settingsEdits[name] = value == settings.flag(name) ? nil : .bool(value)
        })
        .disabled(!model.isAdmin)
    }
}

extension AppModel {
    func saveSettings() {
        let edits = settingsEdits
        var changes: [String: JSONValue] = [:]
        for (name, value) in edits {
            if let label = ServerSettingsPage.numbers[name] {
                guard let number = Input.wholeNumber(value.text) else { return problem = tr("FieldsPanel", "EnterWholeNumber.Message", trLabel("SettingsPage", label)) }
                changes[name] = .int(number)
            } else if case .string(let text) = value { changes[name] = text.orNull } else { changes[name] = value }
        }
        perform(trLabel("SettingsPage", "btnSave.Text")) { [self] session, _ in
            try await session.saveSettings(changes)
            for (name, value) in edits where settingsEdits[name] == value { settingsEdits[name] = nil } // not what was typed since
            notify(tr("SettingsPage", "SettingsSaved.Message"))
        }
    }
}
