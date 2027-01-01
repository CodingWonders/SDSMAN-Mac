// SPDX-License-Identifier: GPL-3.0-or-later
import SDSCore
import SwiftUI

private func W(_ key: String) -> String { trLabel("DriverPackWizard", key) }

/// Adds the drivers of a pack, with a driver group for each computer model.
struct DriverPackWizard: View {
    private enum Step { case source, model, drivers, review }
    private enum Origin: Equatable { case file(URL, Date?), catalog(CatalogPack) }

    let model: AppModel, session: Session
    @State private var step = Step.source
    @State private var isFile = true
    @State private var file: URL?
    @State private var maker = DriverCatalog.makers[0]
    @State private var packs: [CatalogPack] = []
    @State private var search = ""
    @State private var pack: CatalogPack?
    // What was unpacked, and from what.
    @State private var origin: Origin?
    @State private var folder: TemporaryFolder?
    @State private var content: DriverPackContent?
    @State private var chosen: Set<Int> = []
    @State private var withX86 = false
    @State private var isEnabled = true
    // What goes on
    @State private var status = ""
    @State private var fraction: Double?
    @State private var jobs: [Job] = []
    @Environment(\.dismiss) private var dismiss

    /// - Parameter maker: Starts with the catalog of this manufacturer.
    init(model: AppModel, session: Session, file: URL?, maker: String? = nil) {
        (self.model, self.session) = (model, session)
        _file = State(initialValue: file)
        _isFile = State(initialValue: maker == nil)
        _maker = State(initialValue: maker ?? DriverCatalog.makers[0])
    }

    private var items: [DriverPackItem] { (content?.items ?? []).enumerated().filter { chosen.contains($0.offset) }.map(\.element) }
    private var groups: [String] {
        var names: [String] = []
        for name in items.compactMap({ $0.target?.groupName }) where !names.contains(name) { names.append(name) }
        return names
    }
    private var architectures: [String] { ["amd64", "arm64"] + (withX86 ? ["x86"] : []) }
    private var shown: [CatalogPack] {
        let words = search.split(separator: " ").map(String.init)
        return packs.filter { $0.matches(words) }
    }

    private var heading: (String, String) {
        switch step {
        case .source: (W("PackSource.Label"), W("ChooseWherePackIs.Message"))
        case .model: (W("ComputerModel.Label"), W("ChooseModelPack.Message"))
        case .drivers: (W("Drivers.Label"), W("ChooseDriversAdd.Message"))
        case .review: (W("ReadyAddDrivers.Label"), W("ReviewYourChoices.Message"))
        }
    }

    var body: some View {
        WizardFrame(title: W("Form.Text"), step: heading.0, note: heading.1, nextTitle: step == .review ? W("Add.Label") : trLabel("LinuxShell", "Next.Label"),
                    status: status, fraction: fraction, back: step == .source || !jobs.isEmpty ? nil : { back() }, cancelled: cancelled, next: next) {
            switch step {
            case .source: form { sourceStep }
            case .model: modelStep
            case .drivers: form { driversStep }
            case .review: form { reviewStep }
            }
        }
    }

    private func form<Rows: View>(@ViewBuilder _ rows: () -> Rows) -> some View {
        Form(content: rows).formStyle(.grouped).scrollBounceBehavior(.basedOnSize)
    }

    @ViewBuilder private var sourceStep: some View {
        Section {
            Picker(W("PackSource.Label"), selection: $isFile) {
                Text(W("rbFile.Text")).tag(true)
                Text(W("rbCatalog.Text")).tag(false)
            }
            .pickerStyle(.radioGroup).labelsHidden()
            if isFile {
                FileRow(title: W("lblFile.Text"), text: file?.path ?? W("BrowseDropFileHere.Message"), types: ["dtdrvpak"]) { file = $0 }
            } else {
                Picker(W("lblMaker.Text"), selection: $maker) { ForEach(DriverCatalog.makers, id: \.self) { Text($0).tag($0) } }
                Text(tr("DriverPackWizard", "lblCatalogNote.Text")).foregroundStyle(.secondary)
                if maker == "Lenovo" { Text(tr("LinuxDrivers", "LenovoNote.Message")).foregroundStyle(.secondary) }
            }
        } footer: { Text(tr("DriverPackWizard", "lblSourceIntro.Text")).foregroundStyle(.secondary) }
    }

    private var modelStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tr("DriverPackWizard", "lblModelIntro.Text")).foregroundStyle(.secondary)
            TextField(W("SearchModel.Message"), text: $search, prompt: Text(W("SearchModel.Message"))).textFieldStyle(.roundedBorder)
            Table(shown, selection: $pack) {
                TableColumn(W("colModel.Text")) { Text($0.model).help($0.ids) }.width(min: 160, ideal: 260)
                TableColumn(W("colSystem.Text")) { Text($0.system) }.width(min: 100, ideal: 170)
                TableColumn(W("colSize.Text")) { Text($0.size > 0 ? Format.bytes($0.size) : "").monospacedDigit() }.width(70)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
    }

    @ViewBuilder private var driversStep: some View {
        if let content {
            Section {
                ForEach(Array(content.items.enumerated()), id: \.offset) { index, item in
                    Toggle(isOn: Binding { chosen.contains(index) } set: { if $0 { chosen.insert(index) } else { chosen.remove(index) } }) {
                        Text(item.name)
                        Text(tr("DriverPackWizard", "DriverCount.Label", item.infFiles.count.formatted()))
                    }
                    .toggleStyle(.checkbox)
                }
            } header: {
                Text(isFile ? tr("DriverPackWizard", "SelectComputers.Message", content.name) : tr("DriverPackWizard", "SelectCategories.Message", content.items.first?.target?.groupName ?? content.name))
            } footer: {
                HStack {
                    Text(tr("ImageAddWizard", "Selected.Label", chosen.count.formatted(), content.items.count.formatted()))
                    Spacer()
                    Button(trLabel("ImageAddWizard", "btnSelectAll.Text")) { chosen = Set(content.items.indices) }
                    Button(trLabel("ImageAddWizard", "btnSelectNone.Text")) { chosen = [] }
                }
            }
            Section {
                Toggle(W("chkX86.Text"), isOn: $withX86)
                Toggle(W("chkEnabled.Text"), isOn: $isEnabled)
            }
        }
    }

    @ViewBuilder private var reviewStep: some View {
        let items = items, groups = groups
        Section {
            if isFile { Text(tr("DriverPackWizard", "PackFile.Label", file?.lastPathComponent ?? "")) } else if let pack {
                Text(tr("DriverPackWizard", "PackOf.Label", groups.first ?? pack.model, pack.system))
            }
            Text(tr("DriverPackWizard", "DriverCount.Label", Set(items.flatMap(\.infFiles)).count.formatted()))
            Text(tr("DriverPackWizard", "Architectures.Label", "x64, ARM64" + (withX86 ? ", x86" : "")))
            Text(tr("DriverPackWizard", "Enabled.Label", tr("DriverPackWizard", isEnabled ? "Yes.Label" : "No.Label")))
        } footer: { Text(tr("DriverPackWizard", "lblReview.Text")).foregroundStyle(.secondary) }
        if !groups.isEmpty {
            Section {
                ForEach(groups, id: \.self) { group in
                    let isKnown = model.driverGroups.contains { $0.name.caseInsensitiveCompare(group) == .orderedSame }
                    Text(group + (isKnown ? "" : tr("DriverPackWizard", "New.Label")))
                }
            } header: { Text(W("DriverGroups.Label")) } footer: {
                let hasNoModel = items.contains { $0.target.map { $0.models.isEmpty } ?? false }
                Text(tr("DriverPackWizard", hasNoModel ? "GroupsWithoutModel.Message" : "GroupsOnlyApply.Message")).foregroundStyle(.secondary)
            }
        }
        Section {
            if items.contains(where: { $0.target == nil }) { Text(tr("DriverPackWizard", "DriversWithoutGroup.Message")) }
            Text(tr("DriverPackWizard", "KeepOpen.Message"))
        }
        .foregroundStyle(.secondary)
    }

    // MARK: Steps

    private func back() {
        step = switch step {
        case .review: .drivers
        case .drivers: isFile ? .source : .model
        default: .source
        }
    }

    private func cancelled() {
        // The server goes on with what it already has.
        if !jobs.isEmpty { follow() }
    }
    private func follow() { model.followDrivers(jobs, groups: groups, isEnabled: isEnabled, onlyFileNames: true) }

    /// Shows how far something is, from any thread.
    private func show(_ text: String) -> @Sendable (Double) -> Void {
        (status, fraction) = (text, nil)
        return { value in Task { @MainActor in if status == text { fraction = value } } }
    }

    private func next() async throws {
        defer { (status, fraction) = ("", nil) }
        switch step {
        case .source:
            if isFile {
                guard let file else { throw SDSError(W("ChoosePackFile.Message")) }
                guard FileManager.default.isReadableFile(atPath: file.path) else { throw SDSError(tr("DriverPackWizard", "FileDoesNotExist.Message", file.path)) }
                let changed = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                try await read(.file(file, changed), file: file.path)
                step = .drivers
            } else {
                let new = try await DriverCatalog.load(maker, progress: show(tr("DriverPackWizard", "DownloadingCatalog.Message", maker)))
                try Task.checkCancellation()
                if new != packs { (packs, pack, search) = (new, nil, "") }
                step = .model
            }
        case .model:
            // One that the search hides was not meant.
            guard let pack, shown.contains(pack) else { throw SDSError(W("SelectModel.Message")) }
            if origin != .catalog(pack) {
                let place = try TemporaryFolder(), target = place.path + "/" + ((pack.url as NSString).lastPathComponent)
                let name = DriverTarget(manufacturer: pack.maker, model: pack.model).groupName
                try await PublicDownload.run(pack, to: target, progress: show(tr("DriverPackWizard", "DownloadingPack.Message", name, pack.size > 0 ? " (\(Format.bytes(pack.size)))" : "")))
                try await read(.catalog(pack), file: target)
                withExtendedLifetime(place) {}
            }
            step = .drivers
        case .drivers:
            if chosen.isEmpty { throw SDSError(W("SelectLeastOneItem.Message")) }
            step = .review
        case .review:
            guard let content else { return }
            let batches = DriverPacks.batches(items), description = tr("DriverPackWizard", "GroupDescription.Message", content.name)
            // After a problem, only what is missing is sent.
            for batch in batches.dropFirst(jobs.count) {
                let part = batches.count > 1 ? tr("DriverPackWizard", "PartOf.Label", (jobs.count + 1).formatted(), batches.count.formatted()) + ": " : ""
                let job = try await session.send(batch, of: content.root, description: description, architectures: architectures, isEnabled: isEnabled) { stage in
                    Task { @MainActor in
                        switch stage {
                        case .packing(let value): (status, fraction) = (part + tr("DriverPackWizard", "Packing.Label", Int(value * 100).formatted()), value)
                        case .sending(let value): (status, fraction) = (part + tr("DriverPackWizard", "Sending.Label", Int(value * 100).formatted()), value)
                        }
                    }
                }
                jobs.append(job)
                if Task.isCancelled { return follow() } // the dialog is gone already
            }
            follow()
            model.refresh()
            dismiss()
        }
    }

    /// Unpacks a pack and reads what is in it, unless that was done before.
    private func read(_ new: Origin, file: String) async throws {
        if origin == new { return }
        let place = try TemporaryFolder(), root = place.path + "/pack", name = (file as NSString).lastPathComponent
        let read: DriverPackContent = try await Work.run(show(tr("DriverPackWizard", "UnpackingFile.Message", name))) { work in
            var maker = ""
            if case .catalog(let pack) = new { maker = pack.maker }
            try DriverPacks.unpack(file, to: root, maker: maker, work)
            if case .catalog(let pack) = new { return try DriverPacks.readFolder(root, of: pack) }
            return try DriverPacks.readPack(root, fileName: name)
        }
        try Task.checkCancellation()
        (origin, folder, content, chosen) = (new, place, read, Set(read.items.indices))
        if case .catalog(let pack) = new { withX86 = pack.only32Bit } else { withX86 = false }
    }
}
