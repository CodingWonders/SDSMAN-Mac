// SPDX-License-Identifier: GPL-3.0-or-later
import SDSCore
import SwiftUI

private func P(_ key: String) -> String { trLabel("DriverPackagePropertiesDialog", key) }
private func G(_ key: String) -> String { trLabel("DriverGroupPropertiesDialog", key) }

// MARK: Packages

struct DriverPackageSheet: View {
    let model: AppModel, session: Session, package: DriverPackage
    @State private var name: String
    @State private var isEnabled: Bool
    @State private var groups: [String]
    @State private var savedGroups: Set<String>

    init(model: AppModel, session: Session, package: DriverPackage) {
        (self.model, self.session, self.package) = (model, session, package)
        _name = State(initialValue: package.displayName ?? "")
        _isEnabled = State(initialValue: package.enabled == true)
        _groups = State(initialValue: package.groups ?? [])
        _savedGroups = State(initialValue: Set(package.groups ?? []))
    }

    private var candidates: [DriverGroup] { model.driverGroups.filter { !groups.contains($0.name) } }

    var body: some View {
        SheetFrame(title: tr("DriverPackagePropertiesDialog", "Properties.Label", package.title), button: trLabel("ImageGroupEditDialog", "Save.Label"),
                   width: 640, height: 580, isReadOnly: !model.isAdmin, accept: save) {
            DialogTabs {
                DialogTab(P("tpGeneral.Text")) { general }
                DialogTab(P("tpDrivers.Text")) { hardware }
                DialogTab(P("tpGroups.Text")) { memberships }
                DialogTab(allSettingsTitle()) { AllSettings(package) }
            }
        }
    }

    private var general: some View {
        Form {
            Section {
                TextField(trLabel("DriversPage", "colName.HeaderText"), text: $name)
                Toggle(P("chkEnabled.Text"), isOn: $isEnabled)
            }
            .disabled(!model.isAdmin)
            Section {
                InfoRow(P("lblProviderCaption.Text"), package.provider)
                InfoRow(P("lblClassCaption.Text"), package.className)
                InfoRow(P("lblClassGuidCaption.Text"), package.classGuid)
                InfoRow(P("lblVersionCaption.Text"), package.version)
                InfoRow(P("lblDateCaption.Text"), Format.day(package.driverDate))
                InfoRow(P("lblArchitectureCaption.Text"), package.architecture)
                InfoRow(P("lblSignedCaption.Text"), yesNo(package.signed))
                InfoRow(P("lblBootCriticalCaption.Text"), yesNo(package.bootCritical))
                InfoRow(P("lblSizeCaption.Text"), Format.bytes(package.sizeBytes))
                InfoRow(P("lblImportedCaption.Text"), Format.date(package.importedUtc))
                InfoRow(P("lblIdCaption.Text"), package.id.description)
                InfoRow(P("lblInfCaption.Text"), [package.folderName, package.infName].compactMap { $0 }.joined(separator: "\\"))
                InfoRow(P("lblCatalogCaption.Text"), package.catalogFile)
                InfoRow(P("lblLocationCaption.Text"), package.uncPath)
            }
        }
        .sheetForm(scrolls: true)
    }

    private var hardware: some View {
        let ids = package.hardwareIds ?? []
        return Form {
            Section(tr("DriverPackagePropertiesDialog", "HardwareIDsPackageInstallsDrivers.Message", ids.count.formatted())) {
                ForEach(Array(ids.enumerated()), id: \.offset) { _, id in
                    VStack(alignment: .leading) {
                        Text(id.hardwareId).font(.callout.monospaced())
                        if let text = id.description, !text.isEmpty { Text(text).foregroundStyle(.secondary) }
                    }
                    .textSelection(.enabled)
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .sheetForm(scrolls: true)
    }

    private var memberships: some View {
        Form {
            Section {
                ForEach(groups, id: \.self) { group in
                    LabeledContent {
                        if model.isAdmin { Button(P("btnRemoveGroup.Text")) { groups.removeAll { $0 == group } }.accessibilityLabel("\(P("btnRemoveGroup.Text")) \(group)") }
                    } label: {
                        Text(group)
                        if let text = model.driverGroups.first(where: { $0.name == group })?.description, !text.isEmpty { Text(text) }
                    }
                }
                if groups.isEmpty { Text(tr("DriverGroupsPage", "None.Label")).foregroundStyle(.secondary) }
            } header: { Text(P("lblGroupsIntro.Text")) } footer: {
                if model.isAdmin {
                    HStack {
                        Spacer()
                        Menu(P("btnAddGroup.Text")) { ForEach(candidates) { group in Button(group.name) { groups.append(group.name) } } }
                            .fixedSize().disabled(candidates.isEmpty)
                    }
                }
            }
        }
        .sheetForm(scrolls: true)
    }

    private func save() async throws {
        let name = name.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { throw SDSError(tr("DriverPackagePropertiesDialog", "EnterNameDriverPackage.Message")) }
        defer { model.refresh() } // part of it may have worked
        try await session.edit(package, name: name == package.displayName ? nil : name, enabled: isEnabled == (package.enabled == true) ? nil : isEnabled)
        for group in groups where !savedGroups.contains(group) {
            try await session.add([package], to: group)
            savedGroups.insert(group)
        }
        for group in savedGroups.subtracting(groups) {
            try await session.remove([package], from: group)
            savedGroups.remove(group)
        }
        model.notify(tr("DriversPage", "DriverPackageSaved.Message"))
    }
}

struct AddToGroupSheet: View {
    let model: AppModel, session: Session, packages: [DriverPackage], groups: [String]
    @State var group: String

    var body: some View {
        SheetFrame(title: packages.count == 1 ? tr("DriverAddToGroupDialog", "AddGroup.Label", packages[0].title) : tr("DriverAddToGroupDialog", "AddPackagesGroup.Label", packages.count.formatted()),
                   button: trLabel("DriverAddToGroupDialog", "btnOk.Text")) {
            try await session.add(packages, to: group)
            model.notify(countText(packages.count, "Package.Added"))
            model.refresh()
        } content: {
            Form { Picker(trLabel("DriverAddToGroupDialog", "lblGroup.Text"), selection: $group) { ForEach(groups, id: \.self) { Text($0).tag($0) } } }.sheetForm()
        }
    }
}

/// Chooses packages for a group.
struct PickPackagesSheet: View {
    let group: String, packages: [DriverPackage]
    let add: @MainActor ([DriverPackage]) async throws -> Void
    @State private var chosen: Set<ItemID> = []
    @State private var search = ""

    private var shown: [DriverPackage] {
        let words = search.split(separator: " ")
        return packages.filter { package in
            let text = [package.title, package.provider, package.className, package.version, package.architecture].compactMap { $0 }.joined(separator: " ")
            return words.allSatisfy { text.localizedCaseInsensitiveContains($0) }
        }
    }

    var body: some View {
        SheetFrame(title: tr("DriverGroupAddPackagesDialog", "AddPackages.Label", group), button: trLabel("DriverGroupAddPackagesDialog", "btnOk.Text"), width: 580, height: 520) {
            let picked = packages.filter { chosen.contains($0.id) }
            if picked.isEmpty { throw SDSError(tr("DriverGroupAddPackagesDialog", "TickPackagesAdd.Message")) }
            try await add(picked)
        } content: {
            Form {
                TextField(tr("DriversPage", "NameProviderHardwareId.Label"), text: $search, prompt: Text(trLabel("DriversPage", "colName.HeaderText"))).labelsHidden()
                Section {
                    ForEach(shown) { package in
                        Toggle(isOn: Binding { chosen.contains(package.id) } set: { if $0 { chosen.insert(package.id) } else { chosen.remove(package.id) } }) {
                            Text(package.title)
                            Text([package.className, package.version, package.architecture].compactMap { $0 }.joined(separator: " · "))
                        }
                        .toggleStyle(.checkbox)
                    }
                } footer: {
                    HStack {
                        Text(tr("ImageAddWizard", "Selected.Label", chosen.count.formatted(), packages.count.formatted()))
                        Spacer()
                        Button(trLabel("ImageAddWizard", "btnSelectAll.Text")) { chosen.formUnion(shown.map(\.id)) }
                        Button(trLabel("ImageAddWizard", "btnSelectNone.Text")) { chosen = [] }
                    }
                }
            }
            .sheetForm(scrolls: true)
        }
    }
}

// MARK: Groups

/// A filter while it is edited: its values are one line of text.
struct DriverFilterRow: Identifiable {
    let id = UUID()
    var type = "Manufacturer", policy = "Include", text = ""

    init() {}
    init(_ filter: Filter) { (type, policy, text) = (filter.type, filter.policy ?? "Include", (filter.values ?? []).joined(separator: ", ")) }

    static func filters(_ rows: [Self]) throws -> [Filter] {
        try rows.map { row in
            let values = row.text.split { $0 == "," || $0 == ";" }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if values.isEmpty { throw SDSError(tr("ImageFilterDialog", "AddLeastOneValue.Message")) }
            return Filter(type: row.type, policy: row.policy, values: values)
        }
    }
}

private struct DriverFilterEditor: View {
    @Binding var rows: [DriverFilterRow]
    var isReadOnly = false
    private static let types = ["Manufacturer", "Model", "ChassisType", "BiosVendor", "BiosVersion", "InstallImage", "OsVersion", "OsEdition", "OsLanguage"]

    var body: some View {
        Section {
            ForEach($rows) { $row in
                HStack {
                    ValuePicker(title: G("colType.HeaderText"), kind: "FilterType", values: Self.types, selection: $row.type).fixedSize()
                    ValuePicker(title: G("colPolicy.HeaderText"), kind: "FilterPolicy", values: ["Include", "Exclude"], selection: $row.policy).fixedSize()
                    TextField(G("colValues.HeaderText"), text: $row.text, prompt: Text(G("colValues.HeaderText")))
                    if !isReadOnly {
                        Button(G("btnRemoveFilter.Text"), systemImage: "minus.circle") { rows.removeAll { $0.id == row.id } }
                            .labelStyle(.iconOnly).buttonStyle(.borderless).help(G("btnRemoveFilter.Text"))
                    }
                }
                .labelsHidden()
                .disabled(isReadOnly)
            }
            if rows.isEmpty { Text(tr("DriverGroupsPage", "None.Label")).foregroundStyle(.secondary) }
        } header: { Text(G("lblFiltersCaption.Text")) } footer: {
            HStack(alignment: .top) {
                Text(tr("DriverGroupPropertiesDialog", "lblFiltersIntro.Text")).foregroundStyle(.secondary)
                Spacer()
                if !isReadOnly { Button(G("btnAddFilter.Text"), systemImage: "plus") { rows.append(DriverFilterRow()) } }
            }
        }
    }
}

private struct DriverGroupFieldRows: View {
    @Binding var fields: Session.DriverGroupFields

    var body: some View {
        TextField(trLabel("DriverGroupEditDialog", "lblName.Text"), text: $fields.name)
        TextField(G("lblDescriptionCaption.Text"), text: $fields.description)
        Picker(G("lblApplicabilityCaption.Text"), selection: $fields.applicability) {
            Text(G("Applicability.Matching.Label")).tag("Matching")
            Text(G("Applicability.All.Label")).tag("All")
        }
        Toggle(G("chkEnabled.Text"), isOn: $fields.isEnabled)
    }
}

extension Session.DriverGroupFields {
    fileprivate func checked(_ rows: [DriverFilterRow]) throws -> Self {
        var fields = self
        fields.name = name.trimmingCharacters(in: .whitespaces)
        if fields.name.isEmpty { throw SDSError(tr("DriverGroupPropertiesDialog", "EnterNameDriverGroup.Message")) }
        fields.filters = try DriverFilterRow.filters(rows)
        return fields
    }
}

struct NewDriverGroupSheet: View {
    let model: AppModel, session: Session
    @State private var fields = Session.DriverGroupFields()
    @State private var filters: [DriverFilterRow] = []

    var body: some View {
        SheetFrame(title: trLabel("DriverGroupEditDialog", "Form.Text"), button: trLabel("DriverGroupEditDialog", "btnOk.Text"), width: 620, height: 480) {
            try await session.createDriverGroup(fields.checked(filters))
            model.notify(tr("DriverGroupsPage", "DriverGroupSaved.Message"))
            model.refresh()
        } content: {
            Form {
                DriverGroupFieldRows(fields: $fields)
                DriverFilterEditor(rows: $filters)
            }
            .sheetForm(scrolls: true)
        }
    }
}

struct DriverGroupSheet: View {
    let model: AppModel, session: Session, group: DriverGroup
    @State private var fields: Session.DriverGroupFields
    @State private var filters: [DriverFilterRow]
    /// Nil until they are read.
    @State private var packages: [DriverPackage]?
    @State private var savedPackages: [DriverPackage] = []
    @State private var problem: String?
    @State private var others: [DriverPackage] = []
    @State private var isPicking = false

    init(model: AppModel, session: Session, group: DriverGroup) {
        (self.model, self.session, self.group) = (model, session, group)
        _fields = State(initialValue: Session.DriverGroupFields(group))
        _filters = State(initialValue: (group.filters ?? []).map(DriverFilterRow.init))
    }

    var body: some View {
        SheetFrame(title: tr("DriverGroupPropertiesDialog", "Properties.Label", group.name), button: trLabel("ImageGroupEditDialog", "Save.Label"),
                   width: 640, height: 540, isReadOnly: !model.isAdmin, accept: save) {
            DialogTabs {
                DialogTab(G("tpGeneral.Text")) {
                    Form {
                        Section { DriverGroupFieldRows(fields: $fields) }.disabled(!model.isAdmin)
                        Section {
                            InfoRow(G("lblPackagesCaption.Text"), (packages?.count ?? group.packageCount)?.formatted())
                            InfoRow(G("lblFiltersCaption.Text"), filters.count.formatted())
                            InfoRow(G("lblCreatedCaption.Text"), Format.date(group.createdUtc))
                            InfoRow(G("lblIdCaption.Text"), group.id.description)
                        }
                    }
                    .sheetForm(scrolls: true)
                }
                DialogTab(G("tpFilters.Text")) {
                    Form { DriverFilterEditor(rows: $filters, isReadOnly: !model.isAdmin) }.sheetForm(scrolls: true)
                }
                DialogTab(G("tpPackages.Text")) { members }
                DialogTab(allSettingsTitle()) { AllSettings(group) }
            }
        }
        .task {
            guard packages == nil else { return }
            do {
                savedPackages = try await session.packages(in: group.name)
                packages = savedPackages
            } catch { problem = tr("DriverGroupPropertiesDialog", "PackagesCouldNotRead.Message", error.localizedDescription) }
        }
        .sheet(isPresented: $isPicking) {
            PickPackagesSheet(group: fields.name, packages: others) { packages = (packages ?? []) + $0 }
        }
    }

    private var members: some View {
        Form {
            if let problem { ProblemLabel(text: problem) }
            Section {
                ForEach(packages ?? []) { package in
                    LabeledContent {
                        if model.isAdmin { Button(G("btnRemovePackage.Text")) { packages?.removeAll { $0.id == package.id } }.accessibilityLabel("\(G("btnRemovePackage.Text")) \(package.title)") }
                    } label: {
                        Text(package.title)
                        Text([package.className, package.version, package.architecture].compactMap { $0 }.joined(separator: " · "))
                    }
                }
            } header: { Text(tr("DriverGroupPropertiesDialog", "PackagesInGroup.Message", (packages?.count ?? 0).formatted())) } footer: {
                if model.isAdmin {
                    HStack {
                        Spacer()
                        Button(G("btnAddPackage.Text"), systemImage: "plus", action: pick).disabled(packages == nil)
                    }
                }
            }
        }
        .sheetForm(scrolls: true)
    }

    private func pick() {
        problem = nil
        Task {
            do {
                let all = try await session.drivers(), inside = Set((packages ?? []).map(\.id))
                others = all.filter { !inside.contains($0.id) }
                if others.isEmpty { problem = tr("DriverGroupPropertiesDialog", all.isEmpty ? "NoDriverPackages.Message" : "EveryPackageInGroup.Message") } else { isPicking = true }
            } catch { problem = error.localizedDescription }
        }
    }

    private func save() async throws {
        let new = try fields.checked(filters)
        defer { model.refresh() } // part of it may have worked
        // The packages first: they are found by the name that the group has now, also when a second try is needed.
        if let packages {
            let old = Set(savedPackages.map(\.id)), now = Set(packages.map(\.id))
            let added = packages.filter { !old.contains($0.id) }, removed = savedPackages.filter { !now.contains($0.id) }
            if !added.isEmpty { try await session.add(added, to: group.name) }
            if !removed.isEmpty { try await session.remove(removed, from: group.name) }
            savedPackages = packages
        }
        if new != Session.DriverGroupFields(group) { try await session.save(new, of: group) }
        if model.page == .driverGroup(group.name) { model.page = .driverGroup(new.name) }
        model.notify(tr("DriverGroupsPage", "DriverGroupSaved.Message"))
    }
}

/// Asks before deleting driver groups; their packages stay unless the user wants them gone, too.
struct DeleteDriverGroupsSheet: View {
    let model: AppModel, session: Session
    @State var groups: [DriverGroup]
    @State var packages: [DriverPackage]
    @State private var alsoPackages = false

    /// Of the packages, those that other groups have too, and these groups.
    private var shared: (count: Int, groups: [String]) {
        let chosen = Set(groups.map(\.name))
        let others = packages.map { Set($0.groups ?? []).subtracting(chosen) }.filter { !$0.isEmpty }
        return (others.count, others.reduce(into: Set()) { $0.formUnion($1) }.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
    }

    var body: some View {
        let question = askAbout("Group.Delete", groups.map(\.name), note: alsoPackages ? "" : tr("DriverGroupsPage", groups.count == 1 ? "PackagesAreKept.Message" : "TheirPackagesAreKept.Message"))
        SheetFrame(title: question.title, button: trLabel("DriverGroupsPage", "btnDelete.Text"), isDestructive: true, accept: delete) {
            Form {
                if !question.text.isEmpty { Text(question.text).fixedSize(horizontal: false, vertical: true) }
                Toggle(tr("LinuxDrivers", groups.count == 1 ? "AlsoPackages.One" : "AlsoPackages.Many", packages.count.formatted()), isOn: $alsoPackages).disabled(packages.isEmpty)
                if alsoPackages, case let shared = shared, shared.count > 0 {
                    Label(tr("LinuxDrivers", "SharedPackages.Message", shared.count.formatted(), shared.groups.prefix(4).joined(separator: ", ") + (shared.groups.count > 4 ? ", …" : "")),
                          systemImage: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor).fixedSize(horizontal: false, vertical: true)
                }
            }
            .sheetForm()
        }
    }

    private func delete() async throws {
        defer { model.refresh() }
        if alsoPackages {
            // One that is gone already is fine. When another stays, its groups stay as well.
            let result = await forEach(packages, name: \.title) { package in
                do { try await session.delete(package) } catch let error as SDSError where error.kind == .status(404) {}
            }
            packages = result.left
            try result.check()
        }
        let count = groups.count, page = model.page
        let result = await forEach(groups, name: \.name) { try await session.delete($0) }
        if case .driverGroup(let name) = page, groups.contains(where: { $0.name == name }), !result.left.contains(where: { $0.name == name }) { model.page = .driverGroups }
        groups = result.left
        try result.check()
        model.notify(countText(count, "Group.Deleted"))
    }
}
