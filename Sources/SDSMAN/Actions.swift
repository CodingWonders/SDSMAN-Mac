// SPDX-License-Identifier: GPL-3.0-or-later
// What the pages can do with their items. Readers get only what changes nothing.
import SDSCore
import SwiftUI

extension AppModel {
    // MARK: Images

    func addImages(to group: String?, file: URL? = nil) {
        present { ImageWizard(model: self, session: $0, group: group, file: file) }
    }

    func actions(for groups: [ImageGroup]) -> [PageAction] {
        guard isAdmin else { return [] }
        let P = { trLabel("ImageGroupsPage", $0) }, one = groups.count == 1 ? groups[0] : nil, names = groups.map(\.name)
        return [
            PageAction(id: "new", title: ellipsis(P("btnNewGroup.Text")), symbol: "folder.badge.plus", shortcut: .new, isInToolbar: true, isForPage: true) { [self] in
                present { ImageGroupSheet(model: self, session: $0, group: nil) }
            },
            PageAction(id: "add", title: ellipsis(P("btnAddImages.Text")), symbol: "plus", shortcut: .init("n", modifiers: [.shift, .command]), isInToolbar: true, isForPage: true) { [self] in addImages(to: one?.name) },
            PageAction(id: "edit", title: ellipsis(P("btnEdit.Text")), symbol: "pencil", shortcut: .edit, isEnabled: one != nil) { [self] in present { ImageGroupSheet(model: self, session: $0, group: one) } },
            PageAction(id: "permissions", title: ellipsis(P("btnPermissions.Text")), symbol: "person.2", isEnabled: one != nil) { [self] in
                if let one { present { GroupPermissionsSheet(model: self, session: $0, group: one) } }
            },
            PageAction(id: "compact", title: ellipsis(P("btnCompact.Text")), symbol: "arrow.down.right.and.arrow.up.left", isEnabled: !groups.isEmpty) { [self] in
                let question = askAbout("Group.Compact", names, note: tr("ImageGroupsPage", "RebuildsResRWMReclaimSpace.Message"))
                ask(question.title, question.text, button: P("btnCompact.Text")) { self.compact(groups) }
            },
            PageAction(id: "delete", title: ellipsis(P("btnDelete.Text")), symbol: "trash", shortcut: .delete, isEnabled: !groups.isEmpty, isDestructive: true) { [self] in
                let count = groups.reduce(0) { $0 + ($1.imageCount ?? 0) }.formatted(), list = names.joined(separator: ", ")
                present { session in
                    DeleteSheet(title: groups.count == 1 ? tr("ImageGroupDeleteDialog", "Delete.Label", list) : tr("ImageGroupDeleteDialog", "DeleteImageGroups.Label", groups.count.formatted()),
                                text: groups.count == 1 ? tr("ImageGroupDeleteDialog", "DeleteImageGroupFolder.Message", list) : tr("ImageGroupDeleteDialog", "DeleteTheseImageGroupsTheir.Message", list),
                                also: groups.count == 1 ? tr("ImageGroupDeleteDialog", "AlsoDeleteImageSContains.Message", count) : tr("ImageGroupDeleteDialog", "AlsoDeleteImageSThey.Message", count),
                                button: P("btnDelete.Text"), name: \.name, work: { try await session.delete($0, withImages: $1) },
                                done: { self.notify(countText(groups.count, "Group.Deleted")) }, changed: { self.refresh() }, items: groups)
                }
            },
        ]
    }

    private func compact(_ groups: [ImageGroup]) {
        struct Result: Decodable { var bytesReclaimed: Int64? }
        start(groups, trLabel("ImageGroupsPage", groups.count == 1 ? "CompactGroup.Label" : "CompactGroups.Label"), name: \.name) { try await $0.compact($1) } then: { done in
            let bytes = done.reduce(0) { $0 + ($1.result(as: Result.self)?.bytesReclaimed ?? 0) }
            self.notify(countText(done.count, "Group.Compacted", Format.bytes(bytes)))
        }
    }

    /// Starts a job for each item and follows them. Those that started are followed even when others failed.
    private func start<T: Sendable>(_ items: [T], _ title: String, name: @escaping (T) -> String, _ work: @escaping @MainActor (Session, T) async throws -> Job, then: @escaping @MainActor ([Job]) -> Void) {
        perform(title) { session, _ in
            var jobs: [Job] = []
            let result = await forEach(items, name: name) { jobs.append(try await work(session, $0)) }
            self.follow(jobs, title, then: then)
            if let problem = result.problem { throw SDSError(problem) }
        }
    }

    /// The properties of an item: in the menus, by ⌘I and by a double click. Readers have them, too.
    private func details(isInToolbar: Bool = true, isEnabled: Bool, _ run: @escaping @MainActor () -> Void) -> PageAction {
        PageAction(id: "details", title: trLabel("ImagesPage", "btnDetails.Text"), symbol: "info.circle", shortcut: .details, isEnabled: isEnabled, isInToolbar: isInToolbar, run: run)
    }

    func actions(for images: [InstallImage], in group: String) -> [PageAction] {
        let I = { trLabel("ImagesPage", $0) }, one = images.count == 1 ? images[0] : nil
        let details = details(isEnabled: one != nil) { [self] in
            if let one { present { ImageSheet(model: self, session: $0, image: one) } }
        }
        guard isAdmin else { return [details] }
        let names = images.map(\.name)
        let enables = images.allSatisfy { $0.enabled != true }, others = imageGroups.map(\.name).filter { $0 != group }
        func copy(_ moves: Bool) {
            // A copy may stay in its group under another name.
            let targets = moves ? others : others + [group]
            guard let first = targets.first else { return problem = tr("ImagesPage", "AnotherImageGroupNeeded.Message") }
            present { CopyImagesSheet(model: self, session: $0, moves: moves, targets: targets, images: images, target: first) }
        }
        return [
            PageAction(id: "add", title: ellipsis(I("btnAddImages.Text")), symbol: "plus", shortcut: .new, isInToolbar: true, isForPage: true) { [self] in addImages(to: group) },
            details,
            PageAction(id: "toggle", title: !images.isEmpty && enables ? I("Enable.Label") : I("btnToggle.Text"), symbol: enables ? "checkmark.circle" : "nosign", shortcut: .toggle, isEnabled: !images.isEmpty) { [self] in
                performEach(images, enables ? I("Enable.Label") : I("btnToggle.Text"), name: \.name, done: countText(images.count, enables ? "Image.Enabled" : "Image.Disabled")) { try await $0.enable($1, enables) }
            },
            PageAction(id: "export", title: ellipsis(I("btnExport.Text")), symbol: "square.and.arrow.up", isEnabled: one != nil) { [self] in
                if let one { present { ExportImageSheet(model: self, session: $0, image: one) } }
            },
            PageAction(id: "copy", title: images.count > 1 ? ellipsis(I("CopyImages.Label")) : ellipsis(I("btnCopy.Text")), symbol: "plus.square.on.square", isEnabled: !images.isEmpty) { copy(false) },
            PageAction(id: "move", title: images.count > 1 ? ellipsis(I("MoveImages.Label")) : ellipsis(I("btnMove.Text")), symbol: "folder", isEnabled: !images.isEmpty) { copy(true) },
            PageAction(id: "replace", title: ellipsis(I("btnReplace.Text")), symbol: "arrow.2.squarepath", isEnabled: one != nil) { [self] in
                if let one { present { ReplaceImageSheet(model: self, session: $0, image: one) } }
            },
            PageAction(id: "delete", title: ellipsis(I("btnDelete.Text")), symbol: "trash", shortcut: .delete, isEnabled: !images.isEmpty, isDestructive: true) { [self] in
                let question = askAbout("Image.Delete", names, note: tr("ImagesPage", "DataStaysResRWMUntil.Message", group))
                ask(question.title, question.text, button: I("btnDelete.Text"), isDestructive: true) {
                    self.performEach(images, I("btnDelete.Text"), name: \.name, done: countText(images.count, "Image.Deleted")) { try await $0.delete($1) }
                }
            },
        ]
    }

    // MARK: Computers

    func addComputer() { present { ComputerWizard(model: self, session: $0) } }

    func actions(for computers: [Computer]) -> [PageAction] {
        let C = { trLabel("ComputersPage", $0) }, one = computers.count == 1 ? computers[0] : nil
        let details = details(isEnabled: one != nil) { [self] in
            if let one { present { ComputerSheet(model: self, session: $0, computer: one) } }
        }
        guard isAdmin else { return [details] }
        let names = computers.map { $0.name ?? "" }
        return [
            PageAction(id: "add", title: ellipsis(C("btnAdd.Text")), symbol: "plus", shortcut: .new, isInToolbar: true, isForPage: true) { [self] in addComputer() },
            details,
            PageAction(id: "sync", title: C("btnSync.Text"), symbol: "arrow.triangle.2.circlepath", isEnabled: !computers.isEmpty && server?.activeDirectory != false) { [self] in
                performEach(computers, C("btnSync.Text"), name: { $0.name ?? "" }, done: countText(computers.count, "Computer.Synchronized")) { try await $0.synchronize($1) }
            },
            PageAction(id: "delete", title: ellipsis(C("btnDelete.Text")), symbol: "trash", shortcut: .delete, isEnabled: !computers.isEmpty, isDestructive: true) { [self] in
                let shown = names.prefix(10).joined(separator: ", ") + (names.count > 10 ? " " + tr("Items", "More", (names.count - 10).formatted()) : "")
                present { session in
                    DeleteSheet(title: computers.count == 1 ? tr("ComputerDeleteDialog", "Delete.Label", shown) : tr("ComputerDeleteDialog", "DeleteComputers.Label", computers.count.formatted()),
                                text: computers.count == 1 ? tr("ComputerDeleteDialog", "lblLead.Text") : tr("ComputerDeleteDialog", "DeletingTheseComputersRemovesTheir.Message", shown),
                                also: computers.count == 1 ? trLabel("ComputerDeleteDialog", "chkDeleteFromDirectory.Text") : trLabel("ComputerDeleteDialog", "AlsoDeleteActiveDirectoryObjects.Message"),
                                button: C("btnDelete.Text"), name: { $0.name ?? "" }, work: { try await session.delete($0, fromDirectory: $1) },
                                done: { self.notify(countText(computers.count, "Computer.Deleted")) }, changed: { self.refresh() }, items: computers)
                }
            },
        ]
    }

    func actions(for devices: [PendingDevice], shown status: String) -> [PageAction] {
        let details = details(isInToolbar: false, isEnabled: devices.count == 1) { [self] in present { _ in DeviceSheet(device: devices[0]) } }
        guard isAdmin else { return [details] }
        let P = { trLabel("PendingDevicesPage", $0) }, open = !devices.isEmpty && devices.allSatisfy { $0.status == "Pending" }
        let question = switch status {
        case "Pending": P("DeleteEveryPendingRecord.Message")
        case "Approved": P("DeleteEveryApprovedRecord.Message")
        case "Rejected": P("DeleteEveryRejectedRecord.Message")
        default: P("DeleteEveryRecord.Message")
        }
        return [
            PageAction(id: "approveAll", title: ellipsis(P("btnApproveAll.Text")), symbol: "checkmark.circle.badge.plus", isForPage: true) { [self] in present { ApproveSheet(model: self, session: $0, devices: nil) } },
            PageAction(id: "deleteAll", title: ellipsis(P("btnDeleteRecords.Text")), symbol: "trash.slash", isForPage: true) { [self] in
                ask(question, "", button: P("btnDelete.Text"), isDestructive: true) {
                    self.perform(P("DeleteDeviceRecords.Label")) { session, _ in
                        let count = try await session.deleteDeviceRecords(status: status)
                        self.notify(count.map { tr("PendingDevicesPage", "DeletedRecordS.Message", $0.formatted()) } ?? P("RecordsDeleted.Message"))
                    }
                }
            },
            details,
            PageAction(id: "approve", title: ellipsis(P("btnApprove.Text")), symbol: "checkmark", shortcut: .init(.return), isEnabled: open, isInToolbar: true) { [self] in present { ApproveSheet(model: self, session: $0, devices: devices) } },
            PageAction(id: "reject", title: ellipsis(P("btnReject.Text")), symbol: "xmark", isEnabled: open, isInToolbar: true) { [self] in present { RejectSheet(model: self, session: $0, devices: devices) } },
            PageAction(id: "delete", title: ellipsis(P("DeleteRecord.Label")), symbol: "trash", shortcut: .delete, isEnabled: !devices.isEmpty, isDestructive: true) { [self] in
                let question = askAbout("Record.Delete", devices.map(\.id.description))
                ask(question.title, question.text, button: P("btnDelete.Text"), isDestructive: true) {
                    self.performEach(devices, P("DeleteRecord.Label"), name: \.id.description, done: countText(devices.count, "Record.Deleted")) { try await $0.delete($1) }
                }
            },
        ]
    }

    func actions(for entries: [ClientLogEntry]) -> [PageAction] {
        [details(isEnabled: !entries.isEmpty) { [self] in
            if entries.count == 1 { return present { _ in LogEntrySheet(entry: entries[0]) } }
            present { _ in TextSheet(title: tr("ClientLogsPage", "LogEntries.Label", entries.count.formatted()), text: RawItem(entries).json) }
        }]
    }

    // MARK: Multicast

    func addTransmission() {
        perform(trLabel("MulticastPage", "btnNew.Text")) { session, _ in
            let images = try await session.allImages()
            try await self.whenFree()
            if images.isEmpty { throw SDSError(tr("SdsPage", "TransmissionNeedsInstallImageAdd.Message")) }
            self.present { TransmissionSheet(model: self, session: $0, images: images) }
        }
    }

    func actions(for items: [Transmission], clients: [MulticastClient]) -> [PageAction] {
        guard isAdmin else { return [] }
        let M = { trLabel("MulticastPage", $0) }, name = { (item: Transmission) in item.name ?? "" }
        let failed = { (item: Transmission) in item.state == "Active" && item.lastError?.isEmpty == false }
        let retries = !items.isEmpty && items.allSatisfy(failed), startTitle = retries ? M("Retry.Label") : M("btnStart.Text")
        let present = clients.filter { $0.leftUtc == nil }, one = items.count == 1 ? items[0] : nil
        return [
            PageAction(id: "new", title: ellipsis(M("btnNew.Text")), symbol: "plus", shortcut: .new, isInToolbar: true, isForPage: true) { [self] in addTransmission() },
            PageAction(id: "start", title: startTitle, symbol: "play", isEnabled: !items.isEmpty && items.allSatisfy { $0.state != "Active" || failed($0) }, isInToolbar: true) { [self] in
                performEach(items, startTitle, name: name, done: countText(items.count, "Transmission.Started")) { try await $0.start($1) }
            },
            PageAction(id: "stop", title: M("btnStop.Text"), symbol: "stop", isEnabled: !items.isEmpty && items.allSatisfy { $0.state == "Active" }, isInToolbar: true) { [self] in
                performEach(items, M("btnStop.Text"), name: name, done: countText(items.count, "Transmission.Stopped")) { try await $0.stop($1) }
            },
            PageAction(id: "disconnect", title: M("btnDisconnect.Text"), symbol: "wifi.slash", isEnabled: one != nil && !present.isEmpty) { [self] in
                guard let one else { return }
                performEach(present, M("btnDisconnect.Text"), name: { $0.computerName ?? $0.macAddress ?? "" }, done: countText(present.count, "Client.Disconnected")) { try await $0.disconnect($1, from: one) }
            },
            PageAction(id: "delete", title: ellipsis(M("btnDelete.Text")), symbol: "trash", shortcut: .delete, isEnabled: !items.isEmpty, isDestructive: true) { [self] in
                let question = askAbout("Transmission.Delete", items.map(name))
                ask(question.title, question.text, button: M("btnDelete.Text"), isDestructive: true) {
                    self.performEach(items, M("btnDelete.Text"), name: name, done: countText(items.count, "Transmission.Deleted")) { try await $0.delete($1) }
                }
            },
        ]
    }

    // MARK: Drivers

    func addDrivers(file: URL? = nil) { present { DriverWizard(model: self, session: $0, file: file) } }
    func addDriverPack(file: URL? = nil) { present { DriverPackWizard(model: self, session: $0, file: file) } }

    /// Reads something for a dialog, then opens it.
    private func open<T, V: View>(_ title: String, _ read: @escaping @MainActor (Session) async throws -> T, _ make: @escaping (Session, T) -> V) {
        perform(title) { session, _ in
            let value = try await read(session)
            try await self.whenFree()
            self.present { make($0, value) }
        }
    }
    private func showProperties(of package: DriverPackage) {
        open(package.title, { try await $0.details(of: package) }) { DriverPackageSheet(model: self, session: $0, package: $1) }
    }

    /// - Parameter group: The page of this group shows them; nil for the page with all.
    func actions(for packages: [DriverPackage], in group: String? = nil) -> [PageAction] {
        let one = packages.count == 1 ? packages[0] : nil
        let details = details(isEnabled: one != nil) { [self] in if let one { showProperties(of: one) } }
        if let group { return actions(for: packages, in: group, details) }
        guard isAdmin else { return [details] }
        let D = { trLabel("DriversPage", $0) }, enables = packages.allSatisfy { $0.enabled != true }
        return [
            PageAction(id: "add", title: ellipsis(D("btnImport.Text")), symbol: "plus", shortcut: .new, isInToolbar: true, isForPage: true) { [self] in addDrivers() },
            PageAction(id: "addPack", title: ellipsis(D("btnAddPack.Text")), symbol: "shippingbox", shortcut: .init("n", modifiers: [.shift, .command]), isInToolbar: true, isForPage: true) { [self] in addDriverPack() },
            details,
            PageAction(id: "toggle", title: !packages.isEmpty && enables ? D("Enable.Label") : D("btnToggle.Text"), symbol: enables ? "checkmark.circle" : "nosign", shortcut: .toggle, isEnabled: !packages.isEmpty) { [self] in
                let changed = packages.filter { ($0.enabled == true) != enables }
                performEach(changed, enables ? D("Enable.Label") : D("btnToggle.Text"), name: \.title, done: countText(changed.count, enables ? "Package.Enabled" : "Package.Disabled")) { try await $0.edit($1, enabled: enables) }
            },
            PageAction(id: "group", title: ellipsis(D("btnAddToGroup.Text")), symbol: "folder.badge.plus", shortcut: .init("g", modifiers: [.option, .command]), isEnabled: !packages.isEmpty) { [self] in
                let targets = driverGroups.map(\.name).filter { group in !packages.allSatisfy { ($0.groups ?? []).contains(group) } }
                guard let first = targets.first else {
                    return problem = tr("DriversPage", driverGroups.isEmpty ? "CreateDriverGroupFirst.Message" : packages.count == 1 ? "PackageAlreadyEveryDriverGroup.Message" : "PackagesAreAlreadyEveryDriver.Message")
                }
                present { AddToGroupSheet(model: self, session: $0, packages: packages, groups: targets, group: first) }
            },
            PageAction(id: "delete", title: ellipsis(D("btnDelete.Text")), symbol: "trash", shortcut: .delete, isEnabled: !packages.isEmpty, isDestructive: true) { [self] in
                let question = askAbout("Package.Delete", packages.map { $0.folderName ?? $0.title }, note: tr("DriversPage", packages.count == 1 ? "FolderDeletedToo.Message" : "TheirFoldersAreDeletedToo.Message"))
                ask(question.title, question.text, button: D("btnDelete.Text"), isDestructive: true) {
                    self.performEach(packages, D("btnDelete.Text"), name: \.title, done: countText(packages.count, "Package.Deleted")) { try await $0.delete($1) }
                }
            },
        ]
    }

    private func actions(for packages: [DriverPackage], in name: String, _ details: PageAction) -> [PageAction] {
        let G = { trLabel("DriverGroupPage", $0) }, group = driverGroups.first { $0.name == name }
        let properties = PageAction(id: "properties", title: G("btnGroupProperties.Text"), symbol: "folder.badge.gearshape", shortcut: .init("i", modifiers: [.shift, .command]), isEnabled: group != nil, isInToolbar: true, isForPage: true) { [self] in
            if let group { showProperties(of: group) }
        }
        guard isAdmin else { return [properties, details] }
        return [
            PageAction(id: "add", title: ellipsis(G("btnAddPackages.Text")), symbol: "plus", shortcut: .new, isEnabled: group != nil, isInToolbar: true, isForPage: true) { [self] in
                open(G("btnAddPackages.Text"), { session in
                    async let all = session.drivers(), inside = session.packages(in: name)
                    let known = Set(try await inside.map(\.id)), others = try await all.filter { !known.contains($0.id) }
                    if others.isEmpty { throw SDSError(tr("DriverGroupPage", known.isEmpty ? "ThereAreNoDriverPackages.Message" : "EveryDriverPackageAlreadyGroup.Message")) }
                    return others
                }) { session, others in
                    PickPackagesSheet(group: name, packages: others) { chosen in
                        try await session.add(chosen, to: name)
                        self.notify(tr("DriverGroupPage", "PackagesAddedGroup.Message"))
                        self.refresh()
                    }
                }
            },
            properties, details,
            PageAction(id: "remove", title: ellipsis(G("btnRemove.Text")), symbol: "folder.badge.minus", shortcut: .delete, isEnabled: !packages.isEmpty) { [self] in
                let question = askAbout("Package.Remove", packages.map(\.title), note: tr("DriverGroupPage", packages.count == 1 ? "LeavesGroupPackageItselfKept.Message" : "TheyLeaveGroupPackagesThemselves.Message", name))
                ask(question.title, question.text, button: G("btnRemove.Text")) {
                    self.perform(G("btnRemove.Text")) { session, _ in
                        try await session.remove(packages, from: name)
                        self.notify(countText(packages.count, "Package.Removed"))
                    }
                }
            },
        ]
    }

    private func showProperties(of group: DriverGroup) {
        // As it is now, not as it was when the page was read.
        open(group.name, { session in
            guard let now = try await session.driverGroups().first(where: { $0.id == group.id }) else { throw SDSError(tr("DriverGroupPage", "DriverGroupNoLongerExists.Message", group.name)) }
            return now
        }) { DriverGroupSheet(model: self, session: $0, group: $1) }
    }

    func actions(for groups: [DriverGroup]) -> [PageAction] {
        let P = { trLabel("DriverGroupsPage", $0) }, one = groups.count == 1 ? groups[0] : nil
        let details = details(isEnabled: one != nil) { [self] in if let one { showProperties(of: one) } }
        guard isAdmin else { return [details] }
        return [
            PageAction(id: "new", title: ellipsis(P("btnNewGroup.Text")), symbol: "folder.badge.plus", shortcut: .new, isInToolbar: true, isForPage: true) { [self] in present { NewDriverGroupSheet(model: self, session: $0) } },
            details,
            PageAction(id: "delete", title: ellipsis(P("btnDelete.Text")), symbol: "trash", shortcut: .delete, isEnabled: !groups.isEmpty, isDestructive: true) { [self] in
                open(P("btnDelete.Text"), { session in
                    var packages: [DriverPackage] = []
                    for group in groups { // one that is in several of them counts once
                        for package in try await session.packages(in: group.name) where !packages.contains(where: { $0.id == package.id }) { packages.append(package) }
                    }
                    return packages
                }) { DeleteDriverGroupsSheet(model: self, session: $0, groups: groups, packages: $1) }
            },
        ]
    }

    // Packages are dragged as texts: this, and the identifier.
    private static let dragMark = "sdsman-driver-package:"
    func dragText(_ package: DriverPackage) -> String? { isAdmin ? Self.dragMark + package.id.description : nil }

    /// Packages that were dropped on a driver group in the sidebar.
    func addDragged(_ items: [String], to group: String) -> Bool {
        let ids = Set(items.filter { $0.hasPrefix(Self.dragMark) }.map { String($0.dropFirst(Self.dragMark.count)) })
        guard isAdmin, !isAsking, !ids.isEmpty else { return false }
        perform(trLabel("DriversPage", "btnAddToGroup.Text")) { session, _ in
            let packages = try await session.drivers().filter { ids.contains($0.id.description) && !($0.groups ?? []).contains(group) }
            if packages.isEmpty { return }
            try await session.add(packages, to: group)
            self.notify(countText(packages.count, "Package.AddedTo", group))
        }
        return true
    }

    /// Follows jobs that add drivers, then says what came of them.
    func followDrivers(_ jobs: [Job], groups: [String], isEnabled: Bool, onlyFileNames: Bool) {
        follow(jobs, tr("DriverAddWizard", "AddingDrivers.Label")) { [self] done in
            let result = ImportResult(done)
            var text = result.isEmpty ? tr("DriverPackWizard", "NoDriversWereAdded.Message") : tr("DriverPackWizard", "DriversAdded.Message", result.added.formatted(), result.known.formatted())
            if !result.isEmpty, !groups.isEmpty { text += " " + tr("DriverPackWizard", "GroupsUsed.Message", groups.count > 4 ? groups.count.formatted() : groups.joined(separator: ", ")) }
            if !isEnabled, result.added > 0 { text += " " + tr("DriverPackWizard", "NewPackagesAreDisabled.Message") }
            refresh()
            guard result.isEmpty || result.skipped?.isEmpty == false else { return notify(text) }
            // Something to read, not just to notice.
            if result.skipped?.isEmpty == false { text += " " + tr("DriverPackWizard", "SomeFilesWereSkipped.Message") }
            Task {
                try? await whenFree()
                present { _ in TextSheet(title: tr("DriverAddWizard", "AddingDrivers.Label"), text: text + "\n\n" + result.details(onlyFileNames: onlyFileNames)) }
            }
        }
    }

    // MARK: Jobs and server

    func actions(for jobs: [Job], of all: [Job]) -> [PageAction] {
        let J = { trLabel("JobsPage", $0) }, one = jobs.count == 1 ? jobs[0] : nil
        let details = details(isEnabled: !jobs.isEmpty) { [self] in
            let list = jobs.count > 1 ? jobs : all
            present { _ in JobSheet(jobs: list, index: jobs.count == 1 ? list.firstIndex { $0.id == jobs[0].id } ?? 0 : 0) }
        }
        let download = PageAction(id: "download", title: ellipsis(J("btnDownload.Text")), symbol: "arrow.down.circle", isEnabled: one?.hasFile == true, isInToolbar: true) { [self] in
            if let one, let file = AppModel.askWhereToSave(one.result(as: ExportResult.self)?.name ?? "") { self.download(one, to: file) }
        }
        return isAdmin ? [details, download] : [details]
    }

    var overviewActions: [PageAction] {
        guard isAdmin else { return [] }
        let O = { trLabel("OverviewPage", $0) }
        return [
            PageAction(id: "images", title: ellipsis(O("btnAddImages.Text")), symbol: "opticaldisc", isForPage: true) { [self] in addImages(to: nil) },
            PageAction(id: "drivers", title: ellipsis(O("btnImportDrivers.Text")), symbol: "shippingbox", isForPage: true) { [self] in addDrivers() },
            PageAction(id: "computer", title: ellipsis(O("btnAddComputer.Text")), symbol: "desktopcomputer", isForPage: true) { [self] in addComputer() },
            PageAction(id: "transmission", title: ellipsis(O("btnNewTransmission.Text")), symbol: "dot.radiowaves.left.and.right", isForPage: true) { [self] in addTransmission() },
            PageAction(id: "reconcile", title: ellipsis(O("btnReconcile.Text")), symbol: "checklist") { [self] in
                ask(O("btnReconcile.Text"), O("CompareDatabaseIMAGESDRIVERSFolders.Message"), button: O("btnReconcile.Text")) {
                    self.perform(O("btnReconcile.Text")) { session, _ in
                        let report = try await session.reconcile()
                        self.notify(O("ConsistencyCheckFinished.Message"))
                        try await self.whenFree()
                        self.present { _ in TextSheet(title: O("ConsistencyReport.Label"), text: report) }
                    }
                }
            },
        ]
    }
}
