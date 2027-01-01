// SPDX-License-Identifier: GPL-3.0-or-later
import SDSCore
import SwiftUI

private func I(_ key: String) -> String { trLabel("ImagePropertiesDialog", key) }

struct CopyImagesSheet: View {
    let model: AppModel, session: Session, moves: Bool, targets: [String]
    @State var images: [InstallImage]
    @State var target: String
    @State private var name = ""
    @State private var fileName = ""
    @State private var text = ""
    @State private var jobs: [Job] = []

    private var title: String {
        if images.count == 1 { return moves ? tr("ImageCopyDialog", "Move2.Label", images[0].name) : tr("ImageCopyDialog", "Copy.Label", images[0].name) }
        return moves ? tr("ImageCopyDialog", "MoveImages.Label", images.count.formatted()) : tr("ImageCopyDialog", "CopyImages.Label", images.count.formatted())
    }

    var body: some View {
        SheetFrame(title: title, button: moves ? trLabel("ImageCopyDialog", "Move.Label") : trLabel("ImageCopyDialog", "btnOk.Text"), cancelled: follow) {
            let result = await forEach(images, name: \.name) { image in
                jobs.append(try await session.copy(image, to: target, moves: moves, name: name, fileName: fileName, description: text))
            }
            if !result.left.isEmpty { images = result.left }
            try result.check()
            follow()
        } content: {
            Form {
                Picker(trLabel("ImageCopyDialog", "lblTargetGroup.Text"), selection: $target) { ForEach(targets, id: \.self) { Text($0).tag($0) } }
                if images.count == 1 { // several keep their names
                    Section(trLabel("ImageCopyDialog", "lnkMore.Text")) {
                        TextField(trLabel("ImageCopyDialog", "lblImageName.Text"), text: $name, prompt: Text(images[0].name))
                        TextField(trLabel("ImageCopyDialog", "lblFileName.Text"), text: $fileName, prompt: Text(tr("ImageCopyDialog", "DefaultsCurrentName.Label")))
                        TextField(trLabel("ImageCopyDialog", "lblDescription.Text"), text: $text, prompt: Text(images[0].description ?? ""))
                    }
                }
            }
            .sheetForm()
        }
    }

    /// Jobs that were started go on, even when the dialog was cancelled after one failed.
    private func follow() {
        let label = moves ? tr("ImagesPage", "MoveImages.Label") : tr("ImagesPage", "CopyImages.Label"), what = moves ? "Image.Moved" : "Image.Copied"
        model.follow(jobs, label) { model.notify(countText($0.count, what)) }
        jobs = []
    }
}

struct ExportImageSheet: View {
    let model: AppModel, session: Session, image: InstallImage
    @State private var isDownload = true
    @State private var path = ""
    @State private var appends = false
    @State private var name = ""
    @State private var text = ""

    var body: some View {
        SheetFrame(title: tr("ImageExportDialog", "Export.Label", image.name), button: trLabel("ImageExportDialog", "btnOk.Text")) {
            let serverPath = path.trimmingCharacters(in: .whitespaces)
            var destination: URL?
            if isDownload {
                // Asked now, so that nothing pops up when the export ends.
                guard let chosen = AppModel.askWhereToSave(image.name) else { throw CancellationError() }
                destination = chosen
            } else if serverPath.isEmpty { throw SDSError(tr("ImageExportDialog", "EnterWhereSaveFileServer.Message")) }
            let job = try await session.export(image, to: isDownload ? nil : serverPath, appends: appends, name: name, description: text)
            model.follow([job], trLabel("ImagesPage", "btnExport.Text") + " " + image.name) { done in
                if let destination { return model.download(done[0], to: destination) }
                let path = done[0].result(as: ExportResult.self)?.path ?? ""
                model.notify(path.isEmpty ? tr("ImagesPage", "ExportedDestinationPath.Message") : tr("ImagesPage", "Exported.Message", path))
            }
        } content: {
            Form {
                Picker(trLabel("ImagesPage", "btnExport.Text"), selection: $isDownload) {
                    Text(trLabel("ImageExportDialog", "rbDownload.Text")).tag(true)
                    Text(trLabel("ImageExportDialog", "rbServer.Text")).tag(false)
                }
                .pickerStyle(.radioGroup).labelsHidden()
                if !isDownload {
                    TextField(trLabel("SourcePicker", "lblServer.Text"), text: $path, prompt: Text(verbatim: "D:\\exports\\install.wim"))
                    Toggle(trLabel("ImageExportDialog", "chkAppend.Text"), isOn: $appends)
                }
                Section(trLabel("ImageExportDialog", "lnkMore.Text")) {
                    TextField(trLabel("ImageExportDialog", "lblExportName.Text"), text: $name, prompt: Text(image.name))
                    TextField(trLabel("ImageExportDialog", "lblExportDescription.Text"), text: $text, prompt: Text(image.description ?? ""))
                }
            }
            .sheetForm()
        }
    }
}

struct ReplaceImageSheet: View {
    let model: AppModel, session: Session, image: InstallImage
    @State private var uploader = Uploader()
    @State private var index = "1"

    var body: some View {
        @Bindable var uploader = uploader
        SheetFrame(title: tr("ImageReplaceDialog", "Replace.Label", image.name), button: trLabel("ImageReplaceDialog", "btnOk.Text"), width: 540,
                   fraction: uploader.fraction, cancelled: { uploader.discard(session) }) {
            guard let number = Input.wholeNumber(index) else { throw SDSError(tr("ImageReplaceDialog", "EnterWholeNumber.Message", trLabel("ImageReplaceDialog", "lblIndex.Text"))) }
            let source = try await uploader.resolve(session, takesServerPath: true)
            let job = try await session.replace(image, from: source, index: number)
            uploader.keep()
            model.follow([job], trLabel("ImagesPage", "btnReplace.Text") + " " + image.name) { _ in model.notify(tr("ImagesPage", "ImageReplaced.Message")) }
        } content: {
            Form {
                Section {
                    TextField(trLabel("ImageReplaceDialog", "srcSource.ServerCaption"), text: $uploader.serverPath)
                    FileRow(title: trLabel("ImageReplaceDialog", "srcSource.LocalCaption"), text: uploader.file?.path ?? tr("SourcePicker", "BrowseDropFileHere.Message"), types: ["wim", "esd", "swm"]) {
                        uploader.file = $0
                        uploader.serverPath = ""
                    }
                    TextField(trLabel("ImageReplaceDialog", "lblIndex.Text"), text: $index)
                } footer: { Text(tr("ImageReplaceDialog", "lblLead.Text")).foregroundStyle(.secondary) }
            }
            .sheetForm()
        }
    }
}

/// Edits an image, its filters and its permissions.
struct ImageSheet: View {
    let model: AppModel, session: Session, image: InstallImage
    @State private var name: String
    @State private var text: String
    @State private var priority: String
    @State private var isUnattended: Bool
    @State private var unattendName = ""
    @State private var xml: String?
    @State private var filters: [Filter]?
    @State private var filterProblem: String?
    @State private var savedFilters: [Filter]?
    @State private var list: AccessList?
    @State private var savedList: AccessList?
    @State private var edited: EditedFilter?

    private struct EditedFilter: Identifiable { let id = UUID(); var index: Int?, filter: Filter }

    init(model: AppModel, session: Session, image: InstallImage) {
        (self.model, self.session, self.image) = (model, session, image)
        _name = State(initialValue: image.name)
        _text = State(initialValue: image.description ?? "")
        _priority = State(initialValue: image.priority.map { String($0) } ?? "0")
        _isUnattended = State(initialValue: image.hasUnattend == true)
    }

    var body: some View {
        SheetFrame(title: tr("ImagePropertiesDialog", "Properties.Label", image.name), button: trLabel("ImageGroupEditDialog", "Save.Label"), width: 620, height: 560, isReadOnly: !model.isAdmin, accept: save) {
            DialogTabs {
                DialogTab(I("tpGeneral.Text")) { general }
                DialogTab(I("tpFilters.Text")) { filterList }
                DialogTab(I("tpPermissions.Text")) {
                    AccessListEditor(list: $list, inherit: I("chkInherit.Text"), isReadOnly: !model.isAdmin) {
                        let answer = try await session.accessList(of: image)
                        savedList = answer
                        return answer
                    }
                }
                DialogTab(allSettingsTitle()) { AllSettings(image) }
            }
        }
        .task {
            guard filters == nil else { return }
            do {
                let answer = try await session.filters(of: image)
                (filters, savedFilters) = (answer, answer)
            } catch is CancellationError {} catch { filterProblem = error.localizedDescription }
        }
        .sheet(item: $edited) { item in
            FilterSheet(isNew: item.index == nil, filter: item.filter) { new in
                if let index = item.index { filters?[index] = new } else { filters?.append(new) }
            }
        }
    }

    private var general: some View {
        Form {
            Section {
                TextField(trLabel("ImageCopyDialog", "lblImageName.Text"), text: $name)
                TextField(I("lblDescriptionCaption.Text"), text: $text)
                TextField(I("lblPriorityCaption.Text"), text: $priority)
            }
            .disabled(!model.isAdmin)
            Section {
                Toggle(I("chkUnattend.Text"), isOn: $isUnattended)
                if isUnattended {
                    UnattendRow(title: I("lblUnattendFileCaption.Text"), empty: image.hasUnattend == true ? image.unattendUnc ?? tr("ComputerPropertiesDialog", "StoredServer.Label") : "", xml: $xml, name: $unattendName)
                }
            }
            .disabled(!model.isAdmin)
            Section {
                InfoRow(I("lblStateCaption.Text"), Format.list([I(image.status == "Ready" && image.enabled == true ? "Online.Label" : "Offline.Label"), image.status == "Ready" ? "" : valueText("ImageStatus", image.status), image.statusMessage ?? ""]))
                InfoRow(I("lblArchitectureCaption.Text"), image.architecture)
                InfoRow(trLabel("ImagesPage", "colVersion.HeaderText"), [image.version, image.editionId].compactMap { $0 }.joined(separator: " "))
                InfoRow(trLabel("ImagesPage", "colLanguages.HeaderText"), Format.list(image.languages))
                InfoRow(I("lblGroupCaption.Text"), image.groupName)
                InfoRow(I("lblFileNameCaption.Text"), image.fileName)
                InfoRow(I("lblSizeCaption.Text"), Format.bytes(image.totalBytes))
                InfoRow(I("lblCreatedCaption.Text"), Format.date(image.createdUtc))
                InfoRow(I("lblModifiedCaption.Text"), Format.date(image.modifiedUtc))
                InfoRow(I("lblHalCaption.Text"), image.hal)
            }
        }
        .sheetForm(scrolls: true)
    }

    private var filterList: some View {
        Form {
            Section {
                if let filters {
                    ForEach(Array(filters.enumerated()), id: \.offset) { index, filter in
                        HStack {
                            VStack(alignment: .leading) {
                                Text("\(valueText("FilterType", filter.type)) – \(valueText("FilterOperator", filter.policy))")
                                Text((filter.values ?? []).joined(separator: "; ")).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if model.isAdmin {
                                Button(I("btnEditFilter.Text")) { edited = EditedFilter(index: index, filter: filter) }
                                Button(I("btnRemoveFilter.Text"), role: .destructive) { self.filters?.remove(at: index) }
                            }
                        }
                    }
                    if filters.isEmpty, !model.isAdmin { Text(tr("DriverGroupsPage", "None.Label")).foregroundStyle(.secondary) }
                    if model.isAdmin { Button(I("btnAddFilter.Text"), systemImage: "plus") { edited = EditedFilter(index: nil, filter: Filter(type: "Manufacturer", policy: "Include", values: [])) } }
                } else if let filterProblem {
                    ProblemLabel(text: tr("ImagePropertiesDialog", "FiltersCouldNotRead.Message", filterProblem))
                } else { ProgressView() }
            } footer: { Text(tr("ImagePropertiesDialog", "lblFiltersIntro.Text")).foregroundStyle(.secondary) }
        }
        .sheetForm(scrolls: true)
    }

    private func save() async throws {
        let name = name.trimmingCharacters(in: .whitespaces), text = text.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { throw SDSError(tr("ImagePropertiesDialog", "EnterNameImage.Message")) }
        guard let number = Input.wholeNumber(priority) else { throw SDSError(tr("ImagePropertiesDialog", "PriorityEnterWholeNumber.Message")) }
        if isUnattended, xml == nil, image.hasUnattend != true { throw SDSError(tr("ImagePropertiesDialog", "SelectUnattendFileImageInstalls.Message")) }
        defer { model.refresh() } // when one step fails, those before it are saved
        if name != image.name || text != image.description ?? "" || number != image.priority ?? 0 { try await session.edit(image, name: name, description: text, priority: number) }
        if !isUnattended {
            if image.hasUnattend == true { try await session.setUnattend(nil, of: image) }
        } else if let xml { try await session.setUnattend(xml, of: image) }
        if let filters, filters != savedFilters {
            try await session.set(filters, of: image)
            savedFilters = filters
        }
        if let list, list != savedList {
            try await session.set(list, of: image)
            savedList = list
        }
        model.notify(tr("ImagesPage", "ImageSaved.Message"))
    }
}

struct FilterSheet: View {
    let isNew: Bool
    @State var filter: Filter
    let save: (Filter) -> Void
    @State private var value = ""

    private static let types = ["Manufacturer", "Model", "ChassisType", "BiosVendor", "BiosVersion", "Uuid"]
    /// The names that computers report, always in English.
    private static let chassis = [
        "Advanced TCA", "All-in-One", "Bus Expansion Chassis", "Compact PCI", "Desktop", "Docking Station", "Expansion Chassis", "Handheld", "Laptop",
        "Low Profile Desktop", "Lunch Box", "Main System Chassis", "Mini Tower", "Multi System Chassis", "Notebook", "Other", "Peripheral Chassis", "Pizza Box",
        "Portable", "Rack Mount Chassis", "Sealed Case Computer", "Space Saving", "Storage Chassis", "Sub Chassis", "Sub-Notebook", "Tower", "Unknown Chassis"]

    private var hint: String {
        switch filter.type {
        case "Manufacturer": tr("ImageFilterDialog", "ManufacturerComputersSMBIOSDataExample.Message")
        case "Model": tr("ImageFilterDialog", "ModelComputersSMBIOSDataExample.Message")
        case "ChassisType": tr("ImageFilterDialog", "ChassisTypeComputerReportsPick.Message")
        case "BiosVendor": tr("ImageFilterDialog", "BIOSVendorExampleAmericanMegatrends.Message")
        case "BiosVersion": tr("ImageFilterDialog", "BIOSVersionComputerReports.Message")
        case "Uuid": tr("ImageFilterDialog", "ComputersSMBIOSUUIDAsGUID.Message")
        default: ""
        }
    }

    var body: some View {
        SheetFrame(title: isNew ? tr("ImageFilterDialog", "Form.Text") : tr("ImageFilterDialog", "EditFilter.Label"), button: trLabel("ImageFilterDialog", "btnOk.Text"), height: 460) {
            try add()
            let values = filter.values ?? []
            if values.isEmpty { throw SDSError(tr("ImageFilterDialog", "AddLeastOneValue.Message")) }
            if filter.type == "Uuid", let bad = values.first(where: { Input.guid($0) == nil }) { throw SDSError(tr("ImageFilterDialog", "NotUUIDRemoveChooseAnother.Message", bad)) }
            save(filter)
        } content: {
            Form {
                Section {
                    ValuePicker(title: trLabel("ImageFilterDialog", "lblType.Text"), kind: "FilterType", values: Self.types, selection: $filter.type)
                    ValuePicker(title: trLabel("ImageFilterDialog", "lblOperator.Text"), kind: "FilterOperator", values: ["Include", "Exclude"],
                                selection: Binding { filter.policy ?? "Include" } set: { filter.policy = $0 })
                    HStack {
                        if filter.type == "ChassisType" {
                            Picker(trLabel("ImageFilterDialog", "ChassisType.Label"), selection: $value) {
                                Text("—").tag("")
                                ForEach(Self.chassis, id: \.self) { Text($0).tag($0) }
                            }
                        } else {
                            TextField(trLabel("ImageFilterDialog", "lblValue.Text"), text: $value)
                        }
                        Button(trLabel("ImageFilterDialog", "btnAddValue.Text")) { try? add() }.disabled(value.isEmpty || (filter.type == "Uuid" && Input.guid(value) == nil))
                    }
                } footer: { Text(tr("ImageFilterDialog", "CaseIgnoredComputerDoesNot.Message", hint)).foregroundStyle(.secondary) }
                Section(filter.policy == "Exclude" ? trLabel("ImageFilterDialog", "ClientsValueMustNoneThese.Message") : trLabel("ImageFilterDialog", "lblValues.Text")) {
                    ForEach(filter.values ?? [], id: \.self) { item in
                        LabeledContent(item) { Button(trLabel("ImageFilterDialog", "btnRemoveValue.Text")) { filter.values?.removeAll { $0 == item } } }
                    }
                }
            }
            .sheetForm(scrolls: true)
            .onChange(of: filter.type) { value = "" }
        }
    }

    private func add() throws {
        let new = value.trimmingCharacters(in: .whitespaces)
        if new.isEmpty { return }
        if filter.type == "Uuid", Input.guid(new) == nil { throw SDSError(tr("ImageFilterDialog", "NotUUIDEnterAsGUID.Message", new)) }
        if !(filter.values ?? []).contains(where: { $0.caseInsensitiveCompare(new) == .orderedSame }) { filter.values = (filter.values ?? []) + [new] }
        value = ""
    }
}
