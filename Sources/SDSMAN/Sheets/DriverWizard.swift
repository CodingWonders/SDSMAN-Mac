// SPDX-License-Identifier: GPL-3.0-or-later
import SDSCore
import SwiftUI

private func W(_ key: String) -> String { trLabel("DriverAddWizard", key) }

/// Adds the drivers of a ZIP file, or of a folder that the server sees.
struct DriverWizard: View {
    private enum Step: Int { case source, groups, settings, review }
    private enum Target { case existing, new, none }

    let model: AppModel, session: Session
    @State private var step = Step.source
    @State private var isLocal = true
    @State private var uploader: Uploader
    @State private var target: Target
    @State private var chosen: Set<String> = []
    @State private var newName = ""
    @State private var newText = ""
    @State private var created: String?
    @State private var allArchitectures = true
    @State private var architectures: Set<String> = ["amd64"]
    @State private var isEnabled = true
    @Environment(\.dismiss) private var dismiss

    private static let known = [("amd64", "chkAmd64.Text"), ("arm64", "chkArm64.Text"), ("x86", "chkX86.Text")]

    init(model: AppModel, session: Session, file: URL?) {
        (self.model, self.session) = (model, session)
        let uploader = Uploader()
        uploader.file = file
        _uploader = State(initialValue: uploader)
        // From the page of a group, the drivers most likely belong there.
        var group: String?
        if case .driverGroup(let name) = model.page { group = name }
        _target = State(initialValue: model.driverGroups.isEmpty ? .new : .existing)
        _chosen = State(initialValue: Set([group].compactMap { $0 }))
    }

    private var name: String { newName.trimmingCharacters(in: .whitespaces) }
    private var groups: [String] {
        switch target {
        case .existing: model.driverGroups.map(\.name).filter(chosen.contains)
        case .new: [name]
        case .none: []
        }
    }
    private var picked: [String] { Self.known.map(\.0).filter(architectures.contains) }

    private var heading: (String, String) {
        switch step {
        case .source: (W("DriverLocation.Label"), W("ChooseWhereDriversAre.Message"))
        case .groups: (W("DriverGroups.Label"), W("ChooseWhichDriverGroupsGive.Message"))
        case .settings: (W("DriverSettings.Label"), W("ChooseWhichDriversAddWhether.Message"))
        case .review: (W("ReadyAddDrivers.Label"), W("ReviewYourChoices.Message"))
        }
    }

    var body: some View {
        WizardFrame(title: W("Form.Text"), step: heading.0, note: heading.1, nextTitle: step == .review ? W("Add.Label") : trLabel("LinuxShell", "Next.Label"),
                    fraction: uploader.fraction, back: step == .source ? nil : { step = Step(rawValue: step.rawValue - 1) ?? .source },
                    cancelled: { uploader.discard(session) }, next: next) {
            Form {
                switch step {
                case .source: sourceStep
                case .groups: groupStep
                case .settings: settingsStep
                case .review: reviewStep
                }
            }
            .formStyle(.grouped)
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    @ViewBuilder private var sourceStep: some View {
        Section {
            Picker(W("DriverLocation.Label"), selection: $isLocal) {
                Text(W("rbLocalSource.Text")).tag(true)
                Text(W("rbServerSource.Text")).tag(false)
            }
            .pickerStyle(.radioGroup).labelsHidden()
            if isLocal {
                FileRow(title: W("srcSource.LocalCaption"), text: uploader.file?.path ?? tr("SourcePicker", "BrowseDropFileHere.Message"), types: ["zip"]) { uploader.file = $0 }
            } else {
                TextField(W("srcSource.ServerCaption"), text: $uploader.serverPath)
                Text(tr("DriverAddWizard", "lblServerPath.Text")).foregroundStyle(.secondary)
            }
        } footer: { Text(tr("DriverAddWizard", "lblSourceIntro.Text")).foregroundStyle(.secondary) }
    }

    @ViewBuilder private var groupStep: some View {
        Section {
            Picker(W("DriverGroups.Label"), selection: $target) {
                if !model.driverGroups.isEmpty { Text(W("rbExistingGroups.Text")).tag(Target.existing) }
                Text(W("rbNewGroup.Text")).tag(Target.new)
                Text(W("rbNoGroup.Text")).tag(Target.none)
            }
            .pickerStyle(.radioGroup).labelsHidden()
        } footer: { Text(tr("DriverAddWizard", "lblGroupsIntro.Text")).foregroundStyle(.secondary) }
        switch target {
        case .existing:
            Section {
                ForEach(model.driverGroups) { group in
                    Toggle(isOn: Binding { chosen.contains(group.name) } set: { if $0 { chosen.insert(group.name) } else { chosen.remove(group.name) } }) {
                        Text(group.enabled == true ? group.name : tr("DriverAddWizard", "Disabled.Label", group.name))
                        if let text = group.description, !text.isEmpty { Text(text) }
                    }
                    .toggleStyle(.checkbox)
                }
            }
        case .new:
            Section {
                TextField(W("lblGroupName.Text"), text: $newName)
                TextField(W("lblGroupDescription.Text"), text: $newText)
            }
        case .none:
            Section { Text(tr("DriverAddWizard", "lblNoGroupNote.Text")).foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private var settingsStep: some View {
        Section(W("lblSettingsIntro.Text")) {
            Picker(W("lblSettingsIntro.Text"), selection: $allArchitectures) {
                Text(W("rbAllArchitectures.Text")).tag(true)
                Text(W("rbSomeArchitectures.Text")).tag(false)
            }
            .pickerStyle(.radioGroup).labelsHidden()
            if !allArchitectures {
                ForEach(Self.known, id: \.0) { value, title in
                    Toggle(W(title), isOn: Binding { architectures.contains(value) } set: { if $0 { architectures.insert(value) } else { architectures.remove(value) } }).toggleStyle(.checkbox)
                }
            }
        }
        Section { Toggle(W("chkEnabled.Text"), isOn: $isEnabled) } footer: { Text(tr("DriverAddWizard", "lblEnabledNote.Text")).foregroundStyle(.secondary) }
    }

    @ViewBuilder private var reviewStep: some View {
        Section {
            Text(isLocal ? tr("DriverAddWizard", "FileComputer.Label", uploader.file?.path ?? "") : tr("DriverAddWizard", "PathServer.Label", uploader.serverPath))
            switch target {
            case .none: Text(tr("DriverAddWizard", "DriverGroupsNoneComputersDo.Message"))
            case .new: Text(tr("DriverAddWizard", "DriverGroup.Label", name, created == name ? "" : tr("DriverAddWizard", "New.Label")))
            case .existing: LabeledContent(groups.count == 1 ? W("DriverGroup2.Label") : W("DriverGroups2.Label"), value: groups.joined(separator: ", "))
            }
            Text(tr("DriverAddWizard", "Architectures.Label", allArchitectures ? W("AllDriversSupport.Label") : picked.joined(separator: ", ")))
            Text(tr("DriverAddWizard", "Enabled.Label", tr("DriverAddWizard", isEnabled ? "Yes.Label" : "No.Label")))
        } footer: { Text(tr("DriverAddWizard", "lblReview.Text")).foregroundStyle(.secondary) }
    }

    private func next() async throws {
        switch step {
        case .source:
            if isLocal {
                guard let file = uploader.file else { throw SDSError(W("ChooseZIPFileContainsDrivers.Message")) }
                if file.pathExtension.lowercased() != "zip" { throw SDSError(W("OnlyZIPFileCanSent.Message")) }
            } else if uploader.serverPath.orNull == .null { throw SDSError(W("EnterPathDriversServer.Message")) }
            _ = try await uploader.resolve(session, takesServerPath: !isLocal)
            step = .groups
        case .groups:
            if target == .existing, groups.isEmpty { throw SDSError(W("SelectLeastOneDriverGroup.Message")) }
            if target == .new {
                if name.isEmpty { throw SDSError(W("EnterNameGroup.Message")) }
                if created != name, model.driverGroups.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                    throw SDSError(tr("DriverAddWizard", "GroupAlreadyExistsSelectList.Message", name))
                }
            }
            step = .settings
        case .settings:
            if !allArchitectures, picked.isEmpty { throw SDSError(W("SelectLeastOneArchitecture.Message")) }
            step = .review
        case .review:
            let source = try await uploader.resolve(session, takesServerPath: !isLocal), groups = groups
            if target == .new, created != name {
                var fields = Session.DriverGroupFields()
                (fields.name, fields.description) = (name, newText)
                try await session.createDriverGroup(fields)
                created = name
            }
            let job = try await session.addDrivers(from: source, architectures: allArchitectures ? nil : picked, groups: groups, isEnabled: isEnabled)
            uploader.keep() // the job deletes it when it ends
            model.followDrivers([job], groups: groups, isEnabled: isEnabled, onlyFileNames: isLocal)
            model.refresh()
            dismiss()
        }
    }
}
