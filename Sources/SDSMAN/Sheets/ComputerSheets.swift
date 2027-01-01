// SPDX-License-Identifier: GPL-3.0-or-later
import SDSCore
import SwiftUI

private func W(_ key: String) -> String { trLabel("ComputerAddWizard", key) }
private func C(_ key: String) -> String { trLabel("ComputerPropertiesDialog", key) }

/// Chooses one of the images, or none. One that is gone keeps its place until another is chosen.
private struct ImagePicker: View {
    let title: String, none: String, images: [InstallImage]?
    @Binding var selection: ItemID?

    var body: some View {
        Picker(title, selection: $selection) {
            Text(none).tag(ItemID?.none)
            ForEach((images ?? []).sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }) { Text(name($0)).tag(ItemID?.some($0.id)) }
            if let selection, images?.contains(where: { $0.id == selection }) != true {
                Text(tr("ComputerPropertiesDialog", images == nil ? "Loading.Message" : "ImageNoLongerExists.Message")).tag(ItemID?.some(selection))
            }
        }
    }
    private func name(_ image: InstallImage) -> String { "\(image.groupName ?? ""): \(image.name)" }
}

/// Adds a computer before it boots for the first time.
struct ComputerWizard: View {
    private enum Step: Int { case identity, domain, deployment, unattend, review, done }

    let model: AppModel, session: Session
    @State private var step = Step.identity
    @State private var unattendName = ""
    @State private var fields = Session.ComputerFields()
    @State private var images: [InstallImage]?
    @State private var result: (text: String, isWarning: Bool) = ("", false)
    @Environment(\.dismiss) private var dismiss

    private var heading: (String, String) {
        switch step {
        case .identity: (W("IdentifyComputer.Label"), W("ChooseNameHowSDSRecognizes.Message"))
        case .domain: (W("lblDomain.Text"), W("ChooseWhetherComputerJoinsDomain.Message"))
        case .deployment: (W("BootInstallImages.Label"), W("ChooseWhatComputerBootsWhich.Message"))
        case .unattend: (W("ClientUnattend.Label"), W("AutomateWindowsSetupComputer.Message"))
        case .review: (W("ReadyAddComputer.Label"), W("ReviewYourChoices.Message"))
        case .done: (W("lblDoneTitle.Text"), "")
        }
    }

    var body: some View {
        WizardFrame(title: W("Form.Text"), step: heading.0, note: heading.1,
                    nextTitle: step == .review ? W("Add.Label") : step == .done ? W("Finish.Label") : trLabel("LinuxShell", "Next.Label"), canCancel: step != .done,
                    back: step == .identity || step == .done ? nil : { step = Step(rawValue: step.rawValue - 1) ?? .identity }, cancelled: {}, next: next) {
            Form {
                switch step {
                case .identity:
                    Section { TextField(W("lblName.Text"), text: $fields.name) }
                    Section {
                        TextField(W("lblMacAddress.Text"), text: $fields.macAddress, prompt: Text(verbatim: "00-11-22-33-44-55"))
                        TextField(W("SMBIOSGUID.Label"), text: $fields.smbiosGuid, prompt: Text(verbatim: "4C4C4544-0051-3510-8052-B4C04F4A3132"))
                    } footer: { Text(tr("ComputerAddWizard", "lblIdentityIntro.Text")).foregroundStyle(.secondary) }
                    Section {
                        ArchitecturePicker(title: W("lblArchitecture.Text"), any: W("Any.Label"), selection: $fields.architecture)
                        TextField(W("lblDescription.Text"), text: $fields.description)
                    }
                case .domain:
                    Section {
                        Toggle(W("chkJoinDomain.Text"), isOn: $fields.joinsDomain)
                        TextField(W("lblDomain.Text"), text: $fields.domain, prompt: Text(verbatim: "contoso.com")).disabled(!fields.joinsDomain)
                        TextField(W("lblOrganizationalUnit.Text"), text: $fields.organizationalUnit, prompt: Text(verbatim: "OU=Computers,DC=contoso,DC=com"))
                        TextField(W("lblUser.Text"), text: $fields.user, prompt: Text(verbatim: "DOMAIN\\user"))
                        ValuePicker(title: W("lblJoinRights.Text"), kind: "JoinRights", values: ["JoinOnly", "Full"], selection: $fields.joinRights)
                    } footer: { Text(tr("ComputerAddWizard", "lblDomainNote.Text")).foregroundStyle(.secondary) }
                case .deployment: deployment
                case .unattend:
                    Section { UnattendRow(title: W("ClientUnattend.Label"), empty: W("OneServer.Label"), xml: $fields.unattend, name: $unattendName) }
                        footer: { Text(tr("ComputerAddWizard", "lblUnattendIntro.Text")).foregroundStyle(.secondary) }
                case .review:
                    Section { ForEach(review, id: \.0) { LabeledContent($0.0, value: $0.1) } } footer: { Text(tr("ComputerAddWizard", "lblReview.Text")).foregroundStyle(.secondary) }
                case .done:
                    Section {
                        Label { Text(result.text) } icon: {
                            Image(systemName: result.isWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").foregroundStyle(result.isWarning ? .orange : .green)
                        }
                    }
                    Section {
                        Button(W("chkAddAnother.Text")) {
                            (fields.name, fields.macAddress, fields.smbiosGuid, fields.description) = ("", "", "", "")
                            step = .identity
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollBounceBehavior(.basedOnSize)
        }
        .task { images = try? await session.allImages() }
    }

    @ViewBuilder private var deployment: some View {
        Section {
            TextField(W("lblReferralServer.Text"), text: $fields.referralServer)
            TextField(W("lblBootProgram.Text"), text: $fields.bootProgram)
            TextField(W("lblBootImagePath.Text"), text: $fields.bootImagePath)
        } footer: { Text(tr("ComputerAddWizard", "lblDeploymentNote.Text")).foregroundStyle(.secondary) }
        Section {
            Picker(W("lblImageGroup.Text"), selection: $fields.imageGroup) {
                Text(W("AllGroups.Label")).tag("")
                ForEach(model.imageGroups) { Text($0.name).tag($0.name) }
            }
            .onChange(of: fields.imageGroup) { fields.installImage = nil }
            ImagePicker(title: W("lblInstallImage.Text"), none: W("None.Label"), images: images?.filter { fields.imageGroup.isEmpty || $0.groupName == fields.imageGroup }, selection: $fields.installImage)
        }
    }

    private var review: [(String, String)] {
        let image = images?.first { $0.id == fields.installImage }?.name ?? ""
        let domain = !fields.joinsDomain ? W("No.Label") : fields.domain.orNull == .null ? W("YesDefaultDomainServer.Message") : fields.domain
        return [(W("Name.Label"), fields.name.uppercased()), (W("lblMacAddress.Text"), fields.macAddress), (W("SMBIOSGUID.Label"), fields.smbiosGuid),
                (W("lblArchitecture.Text"), fields.architecture.isEmpty ? W("Any2.Label") : fields.architecture), (W("Description.Label"), fields.description),
                (W("JoinDomain.Label"), domain), (W("OrganizationalUnit.Label"), fields.organizationalUnit),
                (W("MayDeployed.Label"), fields.user.orNull == .null ? "" : "\(fields.user) (\(valueText("JoinRights", fields.joinRights)))"),
                (W("lblReferralServer.Text"), fields.referralServer), (W("lblBootProgram.Text"), fields.bootProgram), (W("BootImage.Label"), fields.bootImagePath),
                (W("ImageGroup.Label"), fields.imageGroup.isEmpty ? W("AllGroups2.Label") : fields.imageGroup), (W("PreselectedImage.Label"), image),
                (W("ClientUnattend.Label"), fields.unattend == nil ? W("OneServer.Label") : W("SpecificComputer.Label"))].filter { !$0.1.isEmpty }
    }

    private func next() async throws {
        switch step {
        case .identity:
            try await session.check(fields)
            step = .domain
        case .review:
            let computer = try await session.add(fields)
            let name = computer.name ?? fields.name
            if computer.directorySync == "Failed" {
                result = (tr("ComputerAddWizard", "WasAddedSDSButNot.Message", name, computer.directoryError ?? "", "\n"), true)
            } else {
                result = (tr("ComputerAddWizard", "WasAddedSDSWillRecognize.Message", name, computer.directorySync == "InSync" ? tr("ComputerAddWizard", "SDSActiveDirectory.Label") : ""), false)
            }
            model.refresh()
            step = .done
        case .done: dismiss()
        default: step = Step(rawValue: step.rawValue + 1) ?? .review
        }
    }
}

struct ComputerSheet: View {
    let model: AppModel, session: Session, computer: Computer
    @State private var unattendName = ""
    @State private var fields: Session.ComputerFields
    @State private var usesUnattend: Bool
    @State private var images: [InstallImage]?

    init(model: AppModel, session: Session, computer: Computer) {
        (self.model, self.session, self.computer) = (model, session, computer)
        _fields = State(initialValue: .init(computer))
        _usesUnattend = State(initialValue: computer.hasClientUnattend == true)
    }

    var body: some View {
        SheetFrame(title: tr("ComputerPropertiesDialog", "Properties.Label", computer.name ?? ""), button: trLabel("ImageGroupEditDialog", "Save.Label"), width: 700, height: 560, isReadOnly: !model.isAdmin, accept: save) {
            DialogTabs {
                DialogTab(C("tpGeneral.Text")) {
                    Form {
                        Section {
                            TextField(W("Name.Label"), text: $fields.name)
                            TextField(C("lblMacCaption.Text"), text: $fields.macAddress)
                            TextField(C("lblGuidCaption.Text"), text: $fields.smbiosGuid)
                            ArchitecturePicker(title: C("lblArchitectureCaption.Text"), any: C("Any.Label"), selection: $fields.architecture)
                            TextField(C("lblDescriptionCaption.Text"), text: $fields.description)
                        }
                        .disabled(!model.isAdmin)
                        Section {
                            InfoRow(C("lblOriginCaption.Text"), valueText("ComputerOrigin", computer.origin))
                            InfoRow(C("lblLastSeenCaption.Text"), computer.lastSeenUtc.map { Format.date($0) } ?? C("Never.Label"))
                            InfoRow(C("lblCreatedCaption.Text"), Format.date(computer.createdUtc))
                            InfoRow(C("lblModifiedCaption.Text"), Format.date(computer.modifiedUtc))
                        }
                    }
                    .sheetForm(scrolls: true)
                }
                DialogTab(C("tpBoot.Text")) {
                    Form {
                        Section {
                            TextField(C("lblReferralCaption.Text"), text: $fields.referralServer)
                            TextField(C("lblBootProgramCaption.Text"), text: $fields.bootProgram)
                            TextField(C("lblBootImageCaption.Text"), text: $fields.bootImagePath)
                            TextField(C("lblImageGroupCaption.Text"), text: $fields.imageGroup)
                            ImagePicker(title: C("lblInstallImageCaption.Text"), none: C("None.Label"), images: images, selection: $fields.installImage)
                        } footer: { Text(tr("ComputerPropertiesDialog", "lblBootIntro.Text")).foregroundStyle(.secondary) }
                        .disabled(!model.isAdmin)
                    }
                    .sheetForm(scrolls: true)
                }
                DialogTab(C("tpUnattend.Text")) {
                    Form {
                        Section {
                            Toggle(C("chkUnattend.Text"), isOn: $usesUnattend)
                            if usesUnattend {
                                UnattendRow(title: C("lblUnattendFileCaption.Text"), empty: computer.hasClientUnattend == true ? C("StoredServer.Label") : "", xml: $fields.unattend, name: $unattendName)
                            }
                        } footer: { Text(tr("ComputerPropertiesDialog", "lblUnattendIntro.Text")).foregroundStyle(.secondary) }
                        .disabled(!model.isAdmin)
                    }
                    .sheetForm(scrolls: true)
                }
                DialogTab(C("tpDomain.Text")) {
                    Form {
                        Section {
                            Toggle(C("chkJoinDomain.Text"), isOn: $fields.joinsDomain)
                            Group {
                                TextField(C("lblDomainCaption.Text"), text: $fields.domain)
                                TextField(C("lblOuCaption.Text"), text: $fields.organizationalUnit)
                                TextField(C("lblUserCaption.Text"), text: $fields.user)
                                ValuePicker(title: C("lblJoinRightsCaption.Text"), kind: "JoinRights", values: ["JoinOnly", "Full"], selection: $fields.joinRights)
                            }
                            .disabled(!fields.joinsDomain)
                        }
                        .disabled(!model.isAdmin)
                        Section {
                            LabeledContent(C("lblSyncCaption.Text"), value: computer.directorySync == "InSync" ? C("Sync.Label") : computer.directorySync == "Failed" ? C("Failed.Label") : C("NotApplicable.Label"))
                            if let name = computer.distinguishedName, !name.isEmpty { LabeledContent(C("lblDnCaption.Text"), value: name).textSelection(.enabled) }
                            if let error = computer.directoryError, !error.isEmpty { ProblemLabel(text: error) }
                        }
                    }
                    .sheetForm(scrolls: true)
                }
                DialogTab(allSettingsTitle()) { AllSettings(computer) }
            }
        }
        .task { images = try? await session.allImages() }
    }

    private func save() async throws {
        if fields.name.orNull == .null { throw SDSError(tr("ComputerPropertiesDialog", "EnterNameComputer.Message")) }
        var sent = fields
        if !usesUnattend {
            sent.unattend = nil
        } else if sent.unattend == nil {
            guard computer.hasClientUnattend == true else { throw SDSError(tr("ComputerPropertiesDialog", "SelectClientUnattendFileComputer.Message")) }
            sent.unattend = try await session.unattend(of: computer) // saving replaces everything
        }
        try await session.save(sent, of: computer)
        model.notify(tr("ComputersPage", "ComputerSaved.Message"))
        model.refresh()
    }
}

struct ApproveSheet: View {
    let model: AppModel, session: Session
    /// Nil means every pending device.
    @State var devices: [PendingDevice]?
    @State private var approval = Session.Approval()

    private func D(_ key: String) -> String { trLabel("DeviceApproveDialog", key) }

    private var title: String {
        guard let devices else { return D("ApproveEveryPendingDevice.Label") }
        return devices.count == 1 ? tr("DeviceApproveDialog", "ApproveRequest.Label", devices[0].id.description) : tr("DeviceApproveDialog", "ApproveRequests.Label", devices.count.formatted())
    }

    var body: some View {
        SheetFrame(title: title, button: D("btnOk.Text"), width: 540, height: 520) {
            defer { model.refresh() }
            guard let now = devices else {
                let count = try await session.approveAll(approval)
                return model.notify(tr("DeviceApproveDialog", "ApprovedDeviceS.Message", count.formatted()))
            }
            let result = await forEach(now, name: { tr("PendingDevicesPage", "Request2.Label", $0.id.description) }) { try await session.approve($0, approval) }
            devices = result.left.isEmpty ? now : result.left
            try result.check()
            model.notify(now.count == 1 ? tr("DeviceApproveDialog", "RequestApproved.Message") : tr("DeviceApproveDialog", "RequestsApproved.Message", now.count.formatted()))
        } content: {
            Form {
                Section {
                    if devices?.count == 1 { // one name does not fit several computers
                        TextField(D("lblComputerName.Text"), text: $approval.name, prompt: Text(D("NamedNamingPolicy.Label")))
                    }
                    TextField(D("lblUser.Text"), text: $approval.user, prompt: Text(D("ComputerNameJoinRights.Message")))
                    TextField(D("lblMessage.Text"), text: $approval.message)
                }
                Section(D("lnkMore.Text")) {
                    ValuePicker(title: D("lblJoinRights.Text"), kind: "JoinRights", values: ["JoinOnly", "Full"], empty: D("ServerDefault.Label"), selection: $approval.joinRights)
                    Picker(D("lblJoinDomain.Text"), selection: $approval.joinsDomain) {
                        Text(D("ServerDefault.Label")).tag(Bool?.none)
                        Text(D("Yes.Label")).tag(Bool?.some(true))
                        Text(D("No.Label")).tag(Bool?.some(false))
                    }
                    TextField(D("lblDomain.Text"), text: $approval.domain)
                    TextField(D("lblOrganizationalUnit.Text"), text: $approval.organizationalUnit)
                    TextField(D("lblReferralServer.Text"), text: $approval.referralServer)
                    TextField(D("lblBootProgram.Text"), text: $approval.bootProgram)
                    TextField(D("lblBootImagePath.Text"), text: $approval.bootImagePath)
                    TextField(D("lblImageGroup.Text"), text: $approval.imageGroup)
                }
            }
            .sheetForm(scrolls: true)
        }
    }
}

struct RejectSheet: View {
    let model: AppModel, session: Session
    @State var devices: [PendingDevice]
    @State private var message = ""

    var body: some View {
        SheetFrame(title: devices.count == 1 ? tr("DeviceRejectDialog", "RejectRequest.Label", devices[0].id.description) : tr("DeviceRejectDialog", "RejectRequests.Label", devices.count.formatted()),
                   button: trLabel("DeviceRejectDialog", "btnOk.Text"), isDestructive: true) {
            let count = devices.count
            let result = await forEach(devices, name: { tr("PendingDevicesPage", "Request2.Label", $0.id.description) }) { try await session.reject($0, message: message) }
            model.refresh()
            if !result.left.isEmpty { devices = result.left }
            try result.check()
            model.notify(countText(count, "Request.Rejected"))
        } content: {
            Form { TextField(devices.count == 1 ? trLabel("DeviceRejectDialog", "lblMessage.Text") : trLabel("DeviceRejectDialog", "MessageClients.Label"), text: $message) }.sheetForm()
        }
    }
}
