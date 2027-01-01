// SPDX-License-Identifier: GPL-3.0-or-later
import SDSCore
import SwiftUI

private func W(_ key: String) -> String { trLabel("ImageAddWizard", key) }

/// Adds the images of a WIM or ESD file to a group.
struct ImageWizard: View {
    private enum Step: Int { case group, file, images, settings, review }

    let model: AppModel, session: Session
    @State private var step = Step.group
    @State private var group: String
    @State private var isNewGroup: Bool
    @State private var newName = ""
    @State private var newText = ""
    @State private var uploader = Uploader()
    @State private var source: FileSource?
    @State private var found: [FoundImage] = []
    @State private var chosen: Set<Int> = []
    @State private var images = Session.NewImages()
    @State private var priority = ""
    @State private var unattendName = ""
    @State private var created: String?
    @Environment(\.dismiss) private var dismiss

    init(model: AppModel, session: Session, group: String?, file: URL?) {
        (self.model, self.session) = (model, session)
        _group = State(initialValue: group ?? model.imageGroups.first?.name ?? "")
        _isNewGroup = State(initialValue: model.imageGroups.isEmpty)
        let uploader = Uploader()
        uploader.file = file
        _uploader = State(initialValue: uploader)
    }

    private var picked: [FoundImage] { found.filter { chosen.contains($0.index) } }
    private var target: String { isNewGroup ? newName.trimmingCharacters(in: .whitespaces) : group }

    private var heading: (String, String) {
        switch step {
        case .group: (W("ImageGroup.Label"), W("ChooseGroupWillHoldImages.Message"))
        case .file: (W("ImageFile.Label"), W("ChooseFileContainsImages.Message"))
        case .images: (W("AvailableImages.Label"), W("ChooseWhichImagesFileAdd.Message"))
        case .settings: (W("ImageSettings.Label"), W("ChooseHowImagesAreShown.Message"))
        case .review: (W("ReadyAddImages.Label"), W("ReviewYourChoices.Message"))
        }
    }

    var body: some View {
        WizardFrame(title: W("Form.Text"), step: heading.0, note: heading.1, nextTitle: step == .review ? W("Add.Label") : trLabel("LinuxShell", "Next.Label"),
                    fraction: uploader.fraction, back: step == .group ? nil : { step = Step(rawValue: step.rawValue - 1) ?? .group },
                    cancelled: { uploader.discard(session) }, next: next) {
            Form {
                switch step {
                case .group: groupStep
                case .file:
                    Section { FileRow(title: W("srcSource.LocalCaption"), text: uploader.file?.path ?? tr("SourcePicker", "BrowseDropFileHere.Message"), types: ["wim", "esd"]) { uploader.file = $0 } }
                        footer: { Text(tr("ImageAddWizard", "lblSourceIntro.Text")).foregroundStyle(.secondary) }
                case .images: imagesStep
                case .settings: settingsStep
                case .review: reviewStep
                }
            }
            .formStyle(.grouped)
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    @ViewBuilder private var groupStep: some View {
        Section {
            Picker(W("ImageGroup.Label"), selection: $isNewGroup) {
                Text(W("rbExistingGroup.Text")).tag(false)
                Text(W("rbNewGroup.Text")).tag(true)
            }
            .pickerStyle(.radioGroup).labelsHidden().disabled(model.imageGroups.isEmpty)
            if isNewGroup {
                TextField(W("lblGroupName.Text"), text: $newName)
                TextField(W("lblGroupDescription.Text"), text: $newText)
            } else {
                Picker(W("ImageGroup.Label"), selection: $group) { ForEach(model.imageGroups) { Text($0.name).tag($0.name) } }
            }
        } footer: { Text(tr("ImageAddWizard", "lblGroupIntro.Text")).foregroundStyle(.secondary) }
    }

    @ViewBuilder private var imagesStep: some View {
        Section {
            ForEach(found) { image in
                Toggle(isOn: Binding { chosen.contains(image.index) } set: { if $0 { chosen.insert(image.index) } else { chosen.remove(image.index) } }) {
                    Text(image.title)
                    Text([image.architecture ?? "", image.version ?? "", Format.list(image.languages), Format.bytes(image.totalBytes)].filter { !$0.isEmpty }.joined(separator: " · "))
                }
                .toggleStyle(.checkbox)
            }
        } footer: {
            HStack {
                Text(tr("ImageAddWizard", "Selected.Label", picked.count.formatted(), found.count.formatted()))
                Spacer()
                Button(W("btnSelectAll.Text")) { chosen = Set(found.map(\.index)) }
                Button(W("btnSelectNone.Text")) { chosen = [] }
            }
        }
    }

    @ViewBuilder private var settingsStep: some View {
        Section {
            if picked.count == 1 {
                TextField(W("lblImageName.Text"), text: $images.name, prompt: Text(picked[0].title))
                TextField(W("lblDescription.Text"), text: $images.description, prompt: Text(picked[0].description ?? ""))
            }
            TextField(W("lblFileName.Text"), text: $images.fileName, prompt: Text(tr("ImageAddWizard", "DefaultsSourceName.Label")))
            TextField(W("lblPriority.Text"), text: $priority)
        }
        Section {
            Toggle(W("chkEnabled.Text"), isOn: $images.isEnabled)
            UnattendRow(title: W("lblUnattend.Text"), empty: "", xml: $images.unattend, name: $unattendName)
        }
    }

    @ViewBuilder private var reviewStep: some View {
        Section {
            LabeledContent(W("ImageGroup.Label"), value: target + (isNewGroup && created != target ? tr("ImageAddWizard", "New.Label") : ""))
            LabeledContent(W("ImageFile.Label"), value: uploader.file?.lastPathComponent ?? "")
            ForEach(picked) { image in
                LabeledContent(picked.count == 1 && images.name.orNull != .null ? images.name : image.title,
                               value: [image.architecture ?? "", image.version ?? "", Format.bytes(image.totalBytes)].filter { !$0.isEmpty }.joined(separator: " · "))
            }
            if images.fileName.orNull != .null { LabeledContent(W("lblFileName.Text"), value: images.fileName) }
            if priority.orNull != .null { LabeledContent(W("lblPriority.Text"), value: priority) }
            LabeledContent(W("chkEnabled.Text"), value: images.isEnabled ? W("Yes.Label") : W("No.Label"))
            LabeledContent(W("lblUnattend.Text"), value: images.unattend == nil ? W("None.Label") : W("Yes.Label"))
        } footer: { Text(tr("ImageAddWizard", "lblReview.Text")).foregroundStyle(.secondary) }
    }

    private func next() async throws {
        switch step {
        case .group:
            if isNewGroup {
                if target.isEmpty { throw SDSError(W("EnterNameGroup.Message")) }
                if !Input.isFileName(target) { throw SDSError(W("GroupFolderServerNameCannot.Message")) }
                if created != target, model.imageGroups.contains(where: { $0.name.caseInsensitiveCompare(target) == .orderedSame }) {
                    throw SDSError(tr("ImageAddWizard", "GroupAlreadyExistsChooseAbove.Message", target))
                }
            } else if group.isEmpty { throw SDSError(W("ChooseImageGroup.Message")) }
            step = .file
        case .file:
            let new = try await uploader.resolve(session, takesServerPath: false)
            if new != source || found.isEmpty {
                let answer = try await session.inspect(new)
                if answer.isEmpty { throw SDSError(W("FileContainsNoImages.Message")) }
                (source, found, chosen) = (new, answer, Set(answer.map(\.index)))
            }
            step = .images
        case .images:
            if picked.isEmpty { throw SDSError(W("SelectLeastOneImage.Message")) }
            if picked.count != 1 { (images.name, images.description) = ("", "") }
            step = .settings
        case .settings:
            if !Input.isFileName(images.fileName.trimmingCharacters(in: .whitespaces)) { throw SDSError(W("FileNameCannotContain.Message")) }
            images.priority = Input.wholeNumber(priority)
            if priority.orNull != .null, images.priority == nil { throw SDSError(W("PriorityMustWholeNumber.Message")) }
            step = .review
        case .review:
            guard let source else { return }
            images.indexes = picked.map(\.index)
            var sent = images
            if picked.count == 1 { // what the fields showed as the default
                if sent.name.orNull == .null { sent.name = picked[0].name ?? "" }
                if sent.description.orNull == .null { sent.description = picked[0].description ?? "" }
            }
            if isNewGroup, created != target {
                try await session.createImageGroup(target, description: newText)
                created = target
            }
            let job = try await session.add(sent, from: source, to: target)
            uploader.keep() // the job deletes it when it ends
            let text = tr("ImageAddWizard", "ImagesWereAdded.Message", target, tr("ImageAddWizard", images.isEnabled ? "ComputersBootNetworkCanInstall.Message" : "TheyAreDisabledEnableThem.Message"))
            model.follow([job], W("AddingImages.Label")) { _ in model.notify(text) }
            model.page = .imageGroup(target)
            model.refresh()
            dismiss()
        }
    }
}
