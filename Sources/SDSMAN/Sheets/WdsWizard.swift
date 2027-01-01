// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SDSCore
import SwiftUI
import UniformTypeIdentifiers

private func M(_ key: String) -> String { trLabel("WdsMigrationWizard", key) }

/// Something of the WDS server that can be chosen; the numbers are positions in the inventory.
enum WdsPart: Hashable {
    case settings, unattend, imageGroup(Int), image(Int, Int), driverGroup(Int), driverPackage(Int), client(Int), transmission(Int)
}

/// The parts as rows, with what is chosen.
struct WdsSelection {
    struct Row: Identifiable {
        let id: WdsPart, title: String, details: String
        var canChoose = true
        var isInside: Bool { if case .image = id { true } else { false } }
    }
    struct Category: Identifiable { let id: String, rows: [Row] }

    let inventory: WdsInventory
    let categories: [Category]
    private(set) var chosen: Set<WdsPart>

    /// - Parameter existing: Names of image groups that SDS has already. Those are not merged.
    init(_ inventory: WdsInventory, existing: [String]) {
        self.inventory = inventory
        categories = Self.rows(inventory, Set(existing.map { $0.lowercased() }))
        chosen = Set(categories.flatMap(\.rows).filter(\.canChoose).map(\.id))
    }

    func has(_ part: WdsPart) -> Bool { chosen.contains(part) }
    func hasAll(of category: Category) -> Bool { category.rows.allSatisfy { !$0.canChoose || chosen.contains($0.id) } }

    /// The images of a group follow it, and a chosen image needs its group.
    mutating func set(_ part: WdsPart, _ isChosen: Bool) {
        if isChosen { chosen.insert(part) } else { chosen.remove(part) }
        switch part {
        case .imageGroup(let group):
            for index in (inventory.imageGroups?[group].images ?? []).indices { if isChosen { chosen.insert(.image(group, index)) } else { chosen.remove(.image(group, index)) } }
        case .image(let group, _): if isChosen { chosen.insert(.imageGroup(group)) }
        default: break
        }
    }
    mutating func set(_ category: Category, _ isChosen: Bool) {
        for row in category.rows where row.canChoose { set(row.id, isChosen) }
    }

    var choices: WdsChoices {
        func pick<T>(_ items: [T]?, _ part: (Int) -> WdsPart) -> [T] { (items ?? []).enumerated().filter { chosen.contains(part($0.offset)) }.map(\.element) }
        var choices = WdsChoices()
        choices.settings = has(.settings)
        choices.unattend = has(.unattend)
        choices.imageGroups = (inventory.imageGroups ?? []).enumerated().filter { has(.imageGroup($0.offset)) }.map { index, group in
            .init(group, images: pick(group.images) { .image(index, $0) })
        }
        choices.driverGroups = pick(inventory.driverGroups, WdsPart.driverGroup)
        choices.driverPackages = pick(inventory.driverPackages, WdsPart.driverPackage)
        choices.clients = pick(inventory.clients, WdsPart.client)
        choices.transmissions = pick(inventory.transmissions, WdsPart.transmission)
        return choices
    }

    private static func rows(_ inventory: WdsInventory, _ existing: Set<String>) -> [Category] {
        func text(_ key: String, _ arguments: String...) -> String { Localizer.current?.text("WdsMigrationWizard", key, arguments) ?? key }
        func disabled(_ isEnabled: Bool?) -> String { isEnabled == false ? tr("WdsMigrationWizard", "Disabled.Label") : "" }
        func filters(_ filters: [Filter]?) -> String { WdsMigrator.describe(filters).isEmpty ? "" : ", " + WdsMigrator.describe(filters) }

        let settings = inventory.settings ?? [:], naming = settings["namingPolicy"]?.text ?? ""
        let answer = settings["answerClients"] == .bool(false) ? tr("WdsMigrationWizard", "NoClients.Label")
            : settings["answerOnlyKnownClients"] == .bool(true) ? tr("WdsMigrationWizard", "KnownClients.Label") : tr("WdsMigrationWizard", "AllClients.Label")
        let logging = settings["clientLoggingEnabled"] == .bool(true) ? tr("WdsMigrationWizard", "On.Label") : tr("WdsMigrationWizard", "Off.Label")
        var server = [Row(id: .settings, title: M("ServerSettings.Label"),
                          details: tr("WdsMigrationWizard", "AnswerNamingLoggingMulticast.Label", answer, naming.isEmpty ? tr("WdsMigrationWizard", "Default.Label") : naming, logging,
                                      settings["multicastStart"]?.text ?? "", settings["multicastEnd"]?.text ?? ""))]
        if !inventory.unattendNames.isEmpty { server.append(Row(id: .unattend, title: M("ClientUnattendFiles.Label"), details: inventory.unattendNames.joined(separator: ", "))) }

        var images: [Row] = []
        for (index, group) in (inventory.imageGroups ?? []).enumerated() {
            let inside = group.images ?? [], isNew = !existing.contains(group.name.lowercased())
            images.append(Row(id: .imageGroup(index), title: tr("WdsMigrationWizard", "Group.Label", group.name),
                              details: isNew ? tr("WdsMigrationWizard", "ImageSCopy.Label", inside.count.formatted(), Format.bytes(group.bytes ?? 0)) : tr("WdsMigrationWizard", "AlreadyExistsSDSSkipped.Label"), canChoose: isNew))
            for (number, image) in inside.enumerated() {
                let unattend = image.hasUnattend == true ? tr("WdsMigrationWizard", "Unattend.Label") : ""
                images.append(Row(id: .image(index, number), title: image.name ?? "",
                                  details: "\(image.fileName ?? ""), \(image.architecture ?? "")" + disabled(image.enabled) + unattend + filters(image.filters), canChoose: isNew))
            }
        }

        let groups = (inventory.driverGroups ?? []).enumerated().map { index, group in
            Row(id: .driverGroup(index), title: tr("WdsMigrationWizard", "Group.Label", group.name),
                details: tr("WdsMigrationWizard", "PackageS.Label", valueText("DriverApplicability", group.sdsApplicability), (group.packageIds?.count ?? 0).formatted(), disabled(group.enabled), filters(group.filters)))
        }
        let packages = (inventory.driverPackages ?? []).enumerated().map { index, package in
            let inside = package.groups ?? []
            return Row(id: .driverPackage(index), title: package.name ?? "",
                       details: Format.list(["\(package.provider ?? "") \(package.version ?? "")", package.className ?? "", package.architecture ?? ""])
                           + (inside.isEmpty ? "" : tr("WdsMigrationWizard", "In.Label", inside.joined(separator: ", "))))
        }
        let clients = (inventory.clients ?? []).enumerated().map { index, client in
            Row(id: .client(index), title: client.name ?? "", details: (client.deviceId ?? "") + (client.group.map { $0.isEmpty ? "" : tr("WdsMigrationWizard", "Group2.Label", $0) } ?? ""))
        }
        let transmissions = (inventory.transmissions ?? []).enumerated().map { index, one in
            Row(id: .transmission(index), title: one.name ?? "", details: "\(one.imageGroup ?? "")\\\(one.fileName ?? ""), \(valueText("MulticastType", one.type))")
        }
        return [Category(id: M("Server.Label"), rows: server), Category(id: M("ImageGroupsInstallImages.Label"), rows: images), Category(id: M("DriverGroupsDriverPackages.Label"), rows: groups + packages),
                Category(id: M("PrestagedDevices.Label"), rows: clients), Category(id: M("MulticastTransmissions.Label"), rows: transmissions)]
    }
}

/// Brings a Windows Deployment Services server over to SDS.
struct WdsWizard: View {
    private enum Step { case welcome, inventory, options, confirm, run, done }

    let model: AppModel, session: Session
    let migration: Migration
    @State private var step = Step.welcome
    @State private var problems: [String]?
    @State private var status = ""
    @State private var selection: WdsSelection?
    @State private var boot: Int?
    @State private var stopsWds = false
    @State private var saveProblem: String?
    @Environment(\.dismiss) private var dismiss

    private var host: String { session.endpoint.host }
    private var heading: (String, String) {
        switch step {
        case .welcome: (M("lblWelcomeTitle.Text"), "")
        case .inventory: (M("ChooseWhatMigrate.Label"), M("ChooseWhichPartsWDSServer.Message"))
        case .options: (M("Options.Label"), M("ChooseBootImageWhatHappens.Message"))
        case .confirm: (M("ReadyMigrate.Label"), M("ReviewChangesWizardAboutMake.Message"))
        case .run: (M("Migrating.Label"), M("WizardBringingWDSServerOver.Message"))
        case .done: (M("lblDoneTitle.Text"), "")
        }
    }
    private var nextTitle: String { step == .confirm ? M("Migrate.Label") : step == .done ? M("Finish.Label") : trLabel("LinuxShell", "Next.Label") }
    private var choices: WdsChoices {
        guard let selection else { return WdsChoices() }
        var choices = selection.choices
        choices.bootImage = boot.map { selection.inventory.sortedBootImages[$0] }
        choices.stopWds = stopsWds
        return choices
    }

    var body: some View {
        @Bindable var migration = migration
        WizardFrame(title: M("Form.Text"), step: heading.0, note: heading.1, nextTitle: nextTitle, status: status,
                    cancelTitle: step == .run ? ellipsis(M("Stop.Label")) : trLabel("MessageBox", "Cancel.Button"), canCancel: step != .done,
                    stop: step == .run ? { migration.asksToStop = true } : nil, canStop: !migration.isStopping,
                    back: back, canGoOn: step != .run && (step != .welcome || problems?.isEmpty == true), cancelled: {}, next: next) {
            switch step {
            case .welcome: welcomeStep
            case .inventory: if let selection { inventoryStep(selection) }
            case .options: optionsStep
            case .confirm: confirmStep
            case .run: runStep
            case .done: doneStep
            }
        }
        .task { await check() }
        .onChange(of: migration.summary != nil) { _, isOver in if isOver { finished() } }
        .onDisappear { migration.abandon() }
        .alert(M("StopMigration.Label"), isPresented: $migration.asksToStop) {
            Button(M("Stop.Label"), role: .destructive) { migration.stop() }
            Button(trLabel("MessageBox", "Cancel.Button"), role: .cancel) {}
        } message: { Text(M("StopMigrationAfterCurrentStep.Message")) }
    }

    // MARK: Steps

    private var welcomeStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(tr("WdsMigrationWizard", "lblWelcome.Text"))
                if let problems {
                    if problems.isEmpty {
                        Label { Text(tr("WdsMigrationWizard", "RunsWDSSDSYouAre.Message", host)) } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                    } else {
                        ProblemLabel(text: tr("WdsMigrationWizard", "MigrationCannotStart.Label", problems.map { "• " + $0 }.joined(separator: "\n")))
                    }
                } else {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(tr("WdsMigrationWizard", "Checking.Message", host)).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func inventoryStep(_ shown: WdsSelection) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tr("WdsMigrationWizard", "lblInventory.Text")).foregroundStyle(.secondary)
            List {
                ForEach(shown.categories) { category in
                    Section {
                        if category.rows.isEmpty { Text(tr("WdsMigrationWizard", "NoneWDS.Label")).foregroundStyle(.secondary) }
                        ForEach(category.rows) { row in
                            Toggle(isOn: Binding { shown.has(row.id) } set: { selection?.set(row.id, $0) }) {
                                Text(row.title)
                                Text(row.details).lineLimit(2)
                            }
                            .toggleStyle(.checkbox)
                            .disabled(!row.canChoose)
                            .padding(.leading, row.isInside ? 20 : 0)
                            .help(row.details)
                        }
                    } header: {
                        if category.rows.contains(where: \.canChoose) {
                            Toggle(category.id, isOn: Binding { shown.hasAll(of: category) } set: { selection?.set(category, $0) }).toggleStyle(.checkbox)
                        } else { Text(category.id) }
                    }
                }
            }
            .listStyle(.bordered)
            ScrollView { Text(notes(shown).map { "• " + $0 }.joined(separator: "\n")).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(height: 64)
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
    }
    private func notes(_ shown: WdsSelection) -> [String] { (shown.inventory.warnings ?? []) + [tr("WdsMigrationWizard", "PendingDeviceRecordsAreNot.Message")] }

    private var optionsStep: some View {
        let images = selection?.inventory.sortedBootImages ?? []
        return Form {
            Section {
                Picker(M("lblBootImage.Text"), selection: $boot) {
                    Text(M("KeepCurrentSDSBootImage.Message")).tag(Int?.none)
                    ForEach(images.indices, id: \.self) { Text(describe(images[$0])).tag(Int?.some($0)) }
                }
                .pickerStyle(.radioGroup)
            } footer: {
                Text(images.isEmpty ? tr("WdsMigrationWizard", "WDSHasNoBootImages.Message") : tr("WdsMigrationWizard", "SDSServesOneBootImage.Message", images.count.formatted())).foregroundStyle(.secondary)
            }
            Section { Toggle(M("chkStopWds.Text"), isOn: $stopsWds) } footer: { Text(tr("WdsMigrationWizard", "lblStopWdsNote.Text")).foregroundStyle(.secondary) }
        }
        .formStyle(.grouped)
        .scrollBounceBehavior(.basedOnSize)
    }
    private func describe(_ image: WdsInventory.BootImage) -> String {
        let details = Format.list([image.architecture ?? "", image.fileName ?? "", Format.bytes(image.size ?? 0)])
        return "\(image.name ?? "") (\(details)\(image.enabled == true ? "" : tr("WdsMigrationWizard", "Disabled.Label")))"
    }

    private var confirmStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("WdsMigrationWizard", "lblConfirm.Text")).foregroundStyle(.secondary)
            TextBox(text: selection.map { choices.summary(of: $0.inventory) } ?? "")
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
    }

    private var runStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            ProgressView(value: min(max(migration.fraction, 0), 1)) { Text(migration.stage) }
            LogBox(lines: migration.lines)
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
    }

    private var doneStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let summary = migration.summary {
                let isGood = summary.failed == 0 && summary.skipped == 0 && !summary.wasStopped
                Label { Text(Migration.describe(summary)) } icon: {
                    Image(systemName: isGood ? "checkmark.circle.fill" : summary.failed > 0 ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(isGood ? .green : summary.failed > 0 ? .red : .orange)
                }
            }
            LogBox(lines: migration.lines)
            HStack {
                Button(ellipsis(M("btnSaveLog.Text")), systemImage: "square.and.arrow.down", action: saveLog)
                if let saveProblem { ProblemLabel(text: saveProblem) }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
    }

    // MARK: Work

    private var back: (() -> Void)? {
        switch step {
        case .inventory: { step = .welcome }
        case .options: { step = .inventory }
        case .confirm: { step = .options }
        default: nil
        }
    }

    private func check() async {
        guard problems == nil else { return }
        var found: [String] = []
        if !model.isAdmin { found.append(tr("WdsMigrationWizard", "YourSDSAccountNotSDS.Message")) }
        do {
            if let status = try await session.wdsStatus() {
                if status.running != true {
                    found.append(status.installed == true ? tr("WdsMigrationWizard", "WDSServiceWDSServerNotRunning.Message", host) : tr("WdsMigrationWizard", "HasNoWindowsDeploymentServices.Message", host))
                }
            } else {
                found.append(tr("WdsMigrationWizard", "SDSServerTooOldMigrate.Message", host))
            }
        } catch { found.append(error.localizedDescription) }
        problems = found
    }

    private func next() async throws {
        switch step {
        case .welcome:
            if selection == nil { try await read() } // what was chosen stays when the user goes back
            step = .inventory
        case .inventory: step = .options
        case .options: step = .confirm
        case .confirm:
            guard let selection else { return }
            step = .run
            migration.start(session, selection.inventory, choices)
        case .run: break
        case .done: dismiss()
        }
    }

    private func read() async throws {
        status = tr("WdsMigrationWizard", "ReadingWDSServerCanTake.Message")
        defer { status = "" }
        do {
            let inventory = try await session.wdsInventory(), groups = try await session.imageGroups()
            try Task.checkCancellation()
            selection = WdsSelection(inventory, existing: groups.map(\.name))
            boot = inventory.sortedBootImages.firstIndex { $0.enabled == true && $0.architecture == "x64" }
        } catch let error as SDSError { throw SDSError(tr("WdsMigrationWizard", "WDSServerCouldNotRead.Message", error.message)) }
    }

    private func finished() {
        step = .done
        if let summary = migration.summary { AccessibilityNotification.Announcement(Migration.describe(summary)).post() }
        model.refresh()
    }

    private func saveLog() {
        let panel = NSSavePanel(), time = Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day().dateTimeSeparator(.space).time(includingFractionalSeconds: false))
        panel.title = M("SaveMigrationLog.Label")
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = tr("WdsMigrationWizard", "WDSMigrationTxt.Label", String(time.prefix(16)).replacing(":", with: ""))
        guard panel.runModal() == .OK, let file = panel.url, let summary = migration.summary else { return }
        do {
            try Data((Migration.describe(summary) + "\n\n" + migration.log + "\n").utf8).write(to: file, options: .atomic)
            saveProblem = nil
        } catch { saveProblem = error.localizedDescription }
    }
}

/// Text to read and to copy from.
private struct TextBox: View {
    let text: String
    var body: some View {
        ScrollView { Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(8) }
            .background(Color(nsColor: .textBackgroundColor))
            .overlay { Rectangle().strokeBorder(.separator) }
    }
}

/// The log, which stays at its end while it grows.
private struct LogBox: View {
    let lines: [Migration.Line]
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) { ForEach(lines) { Text($0.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) } }
                .font(.system(.callout, design: .monospaced))
                .padding(8)
        }
        .defaultScrollAnchor(.bottom)
        .defaultScrollAnchor(.top, for: .alignment)
        .background(Color(nsColor: .textBackgroundColor))
        .overlay { Rectangle().strokeBorder(.separator) }
    }
}
