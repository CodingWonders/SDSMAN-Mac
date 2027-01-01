// SPDX-License-Identifier: GPL-3.0-or-later
// Brings the WDS server that runs next to the SDS server over to SDS. It follows the Qt client step by step.
import Foundation

private func text(_ key: String, _ arguments: String...) -> String { Localizer.current?.text("WdsMigrator", key, arguments) ?? key }

private func isSame(_ a: String?, _ b: String?) -> Bool { (a ?? "").caseInsensitiveCompare(b ?? "") == .orderedSame }

@MainActor
public final class WdsMigrator {
    public enum Level: Sendable { case info, good, warning, error }
    public struct Summary: Equatable, Sendable { public var migrated = 0, skipped = 0, failed = 0, wasStopped = false }

    private let session: Session, inventory: WdsInventory, choices: WdsChoices
    private let logged: (Level, String) -> Void
    /// The name of the stage, or nil while it is still the same, and how far everything is.
    private let progressed: (String?, Double) -> Void
    private var summary = Summary()
    private var driverGroups: [String]?
    private var stage = 0, stageCount = 1
    private var isStopping = false
    /// Between two looks at a job.
    var pause = Duration.seconds(1)

    public init(_ session: Session, _ inventory: WdsInventory, _ choices: WdsChoices, logged: @escaping (Level, String) -> Void, progressed: @escaping (String?, Double) -> Void) {
        (self.session, self.inventory, self.choices, self.logged, self.progressed) = (session, inventory, choices, logged, progressed)
    }

    /// Ends the migration after the current step. A copy that runs on the server is waited for: half a group is of no use.
    public func stop() { isStopping = true }

    /// An item that fails is counted and logged; the others go on.
    public func run() async -> Summary {
        let all: [(Bool, String, () async throws -> Void)] = [
            (choices.settings, text("ServerSettings.Label"), migrateSettings),
            (choices.unattend, text("ClientUnattendFiles.Label"), migrateUnattend),
            (!choices.imageGroups.isEmpty, text("ImageGroupsInstallImages.Label"), migrateImageGroups),
            (choices.bootImage != nil, text("BootImage.Label"), migrateBootImage),
            (!choices.driverGroups.isEmpty, text("DriverGroups.Label"), migrateDriverGroups),
            (!choices.driverPackages.isEmpty, text("DriverPackages.Label"), migrateDriverPackages),
            (!choices.clients.isEmpty, text("PrestagedDevices.Label"), migrateClients),
            (!choices.transmissions.isEmpty, text("MulticastTransmissions.Label"), migrateTransmissions),
            (choices.stopWds, text("WDSService.Label"), stopWds)]
        let stages = all.filter(\.0)
        stageCount = max(1, stages.count)
        do {
            for (index, (_, title, work)) in stages.enumerated() {
                try check()
                stage = index
                progressed(title, Double(index) / Double(stageCount))
                logged(.info, title)
                try await attempt(title, work)
            }
            progressed(text("Done.Label"), 1)
        } catch { // only a stop comes out of the stages
            summary.wasStopped = true
            logged(.warning, text("MigrationStoppedWhatWasMigrated.Message"))
        }
        return summary
    }

    // MARK: Tools

    private func check() throws { if isStopping || Task.isCancelled { throw CancellationError() } }
    private func done(_ message: String) {
        summary.migrated += 1
        logged(.good, message)
    }
    private func skipped(_ message: String) {
        summary.skipped += 1
        logged(.warning, message)
    }
    private func show(_ fraction: Double) { progressed(nil, (Double(stage) + min(max(fraction, 0), 1)) / Double(stageCount)) }

    /// False when the work failed.
    @discardableResult private func attempt(_ what: String, _ work: () async throws -> Void) async throws -> Bool {
        do {
            try await work()
            return true
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            summary.failed += 1
            logged(.error, what + ": " + error.localizedDescription)
            return false
        }
    }

    private func post(_ path: String, _ body: JSONValue? = nil) async throws -> Job { try session.client.decode(await session.client.send("POST", path, body.map { .json($0) })) }
    private static func group(_ name: String, _ rest: String) -> String { "api/image-groups/" + RestClient.segment(name) + rest }

    private func wait(for first: Job, canStop: Bool = false, _ progress: (Double) -> Void = { _ in }) async throws -> Job {
        var job = first, failures = 0
        while !job.isFinished {
            progress((job.progress ?? 0) / 100)
            try await Task.sleep(for: pause)
            if canStop { try check() }
            do {
                job = try await session.job(job.id)
                failures = 0
            } catch let error as SDSError where error.kind == .connection {
                // The job goes on when the server cannot be reached for a moment.
                failures += 1
                if failures > 30 { throw error }
            }
        }
        return job
    }

    private func mustSucceed(_ job: Job, _ message: (String) -> String) throws {
        if job.status != "Succeeded" { throw SDSError(job.error.flatMap { $0.isEmpty ? nil : $0 } ?? message(valueText("JobStatus", job.status))) }
    }

    nonisolated static func architecture(_ name: String?) -> String? {
        switch name?.lowercased() {
        case "x64", "amd64": "amd64"
        case "x86": "x86"
        case "arm64": "arm64"
        default: nil
        }
    }

    public nonisolated static func describe(_ filters: [Filter]?) -> String {
        guard let filters, !filters.isEmpty else { return "" }
        let texts = filters.map { filter in
            let sign = filter.policy == "Exclude" ? "≠" : filter.policy == "Include" ? "=" : filter.policy ?? ""
            return "\(valueText("FilterType", filter.type)) \(sign) \((filter.values ?? []).joined(separator: ", "))"
        }
        return tr("WdsMigrationWizard", "Filters.Label", texts.joined(separator: "; "))
    }

    // MARK: Server

    /// The settings of SDS that say the same as those of WDS.
    nonisolated static func sdsSettings(_ wds: [String: JSONValue]) -> (changes: [String: JSONValue], hasUnknownUnit: Bool) {
        func has(_ name: String) -> Bool { wds[name] != nil && wds[name] != .null }
        func flag(_ name: String, _ missing: Bool = false) -> Bool { has(name) ? wds[name] == .bool(true) : missing }
        func number(_ name: String, _ missing: Int64 = 0) -> Int64 {
            switch wds[name] {
            case .int(let value): value
            case .number(let value): Int64(exactly: value.rounded()) ?? missing
            default: missing
            }
        }
        func string(_ name: String) -> String { (wds[name]?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        var sds: [String: JSONValue] = [:], hasUnknownUnit = false
        func copy(_ from: String, to: String) { if !string(from).isEmpty { sds[to] = wds[from] } }

        sds["responsePolicy"] = !flag("answerClients", true) ? "RespondToNone" : flag("answerOnlyKnownClients") ? "KnownOnly" : "All"
        sds["requireApprovalForUnknown"] = .bool(flag("requireApproval"))
        sds["pendingPollIntervalSeconds"] = .int(number("pollIntervalSeconds", 10))
        sds["pendingMaxRetries"] = .int(number("pollMaxRetry", 2160))
        copy("pendingMessage", to: "pendingMessage")
        sds["pendingRecordRetentionDays"] = .int(number("approvedRetentionDays", 30))
        copy("namingPolicy", to: "namingPolicy")
        let unit = string("ouType").lowercased()
        if unit == "userdomain" {
            sds["accountLocation"] = "UserDomain"
        } else if unit == "userou" {
            sds["accountLocation"] = "UserOrganizationalUnit"
        } else if unit == "serverdomain" || string("newMachineOU").isEmpty {
            sds["accountLocation"] = "ServerDomain"
            hasUnknownUnit = unit == "custom"
        } else {
            sds["accountLocation"] = "Specific"
            sds["organizationalUnit"] = wds["newMachineOU"]
        }
        sds["joinDomain"] = .bool(flag("joinDomain", true))
        copy("defaultJoinRights", to: "defaultJoinRights")
        copy("defaultJoinUser", to: "defaultJoinUser")
        sds["clientLoggingEnabled"] = .bool(flag("clientLoggingEnabled"))
        sds["clientLoggingLevel"] = .string(["None", "Errors", "Warnings", "Info"][Int(min(max(number("clientLogLevel", 3), 0), 3))])
        copy("defaultBootProgram", to: "defaultBootProgram")
        if !string("multicastStart").isEmpty, !string("multicastEnd").isEmpty {
            copy("multicastStart", to: "multicastAddressStart")
            copy("multicastEnd", to: "multicastAddressEnd")
        }
        if number("udpStartPort") > 0, number("udpEndPort") >= number("udpStartPort") {
            sds["multicastPortStart"] = .int(number("udpStartPort"))
            sds["multicastPortEnd"] = .int(number("udpEndPort"))
        }
        let policy = string("slowClientPolicy").lowercased()
        sds["multicastTransferMode"] = !policy.contains("multistream") ? "SingleSession" : number("multistreamCount", 2) >= 3 ? "ThreeStreams" : "TwoStreams"
        sds["multicastSlowClientThresholdKbps"] = .int(policy.contains("autodisconnect") ? number("autoDisconnectKbps") : 0)
        sds["multicastFallbackToUnicast"] = .bool(flag("slowClientFallback", true))
        if number("multicastTtl") > 0 { sds["multicastTimeToLive"] = .int(min(255, number("multicastTtl"))) }
        return (sds, hasUnknownUnit)
    }

    private func migrateSettings() async throws {
        let (changes, hasUnknownUnit) = Self.sdsSettings(inventory.settings ?? [:])
        if hasUnknownUnit { logged(.warning, text("WDSUsesCustomComputerAccount.Message")) }
        try await session.saveSettings(changes)
        done(text("ServerSettingsMigratedAnswerPolicy.Message"))
        logged(.info, text("WDSSettingsWithoutSDSCounterpart.Message"))
    }

    private func migrateUnattend() async throws {
        // WDS has files for BIOS and for UEFI, SDS one for both; the one for BIOS comes first.
        let isUefi = { (name: String) in name.lowercased().hasSuffix("uefi") }
        let names = inventory.unattendNames.filter { !isUefi($0) } + inventory.unattendNames.filter(isUefi)
        var used: [String: String] = [:]
        for name in names {
            try check()
            guard let architecture = Self.architecture(isUefi(name) ? String(name.dropLast(4)) : name) else {
                skipped(text("ClientUnattendSDSHasNo.Message", name))
                continue
            }
            if let other = used[architecture] {
                skipped(text("ClientUnattendSDSAlreadyGets.Message", name, other, architecture))
                continue
            }
            used[architecture] = name
            let xml = inventory.clientUnattend?[name] ?? nil
            if try await attempt(text("ClientUnattend.Label", name), { try await session.setClientUnattend(xml ?? "", for: architecture) }) {
                done(text("ClientUnattendSetFile.Message", architecture, name))
            }
        }
    }

    // MARK: Images

    private func migrateImageGroups() async throws {
        let existing = try await session.imageGroups()
        let total = Double(choices.imageGroups.reduce(0) { $0 + ($1.group.bytes ?? 0) })
        var before = 0.0
        for (index, chosen) in choices.imageGroups.enumerated() {
            try check()
            let name = chosen.group.name, bytes = Double(chosen.group.bytes ?? 0), label = text("ImageGroup.Label", name)
            /// How far all groups are, when this one is that far.
            func fraction(_ part: Double) -> Double { total > 0 ? (before + bytes * part) / total : (Double(index) + part) / Double(choices.imageGroups.count) }
            if existing.contains(where: { isSame($0.name, name) }) {
                skipped(text("ImageGroupAlreadyExistsSDS.Message", name))
            } else {
                var conflict: String?
                let isCopied = try await attempt(label) {
                    logged(.info, text("ServerCopyingImageGroup.Message", name, Format.bytes(chosen.group.bytes ?? 0)))
                    var job: Job
                    do {
                        job = try await post("api/server/wds/image-groups/\(RestClient.segment(name))/copy", .object(["images": .array(chosen.images.map { .string($0.fileName ?? "") })]))
                    } catch let error as SDSError where error.kind == .status(409) {
                        conflict = error.message
                        return
                    }
                    job = try await wait(for: job) { show(fraction($0)) }
                    try mustSucceed(job) { text("CopyJobEndedStatus.Message", $0) }
                    struct Copied: Decodable { var warnings: [String]? }
                    for warning in job.result(as: Copied.self)?.warnings ?? [] { logged(.warning, warning) }
                }
                if let conflict {
                    skipped(label + ": " + conflict)
                } else if isCopied {
                    try await attempt(label) { try await finish(chosen) }
                }
            }
            show(fraction(1))
            before += bytes
        }
    }

    /// What the copy does not bring along: permissions, names, filters.
    private func finish(_ chosen: WdsChoices.ImageGroup) async throws {
        let name = chosen.group.name
        if let acl = chosen.group.acl, acl != .null {
            try await attempt(text("PermissionsImageGroup.Label", name)) { try await session.client.send("PUT", Self.group(name, "/acl"), .json(acl)) }
        }
        let registered = try await session.images(in: name)
        for image in chosen.images {
            let label = name + "\\" + (image.fileName ?? "")
            try await attempt(label) {
                guard let found = registered.first(where: { isSame($0.fileName, image.fileName) }) else { throw SDSError(text("SDSDidNotRegisterCopied.Message")) }
                try await migrate(image, to: "api/images/" + RestClient.segment(found.id.description), label)
            }
        }
        if chosen.images.isEmpty {
            done(text("ImageGroupEmpty.Message", name))
        } else if chosen.images.count < chosen.group.images?.count ?? 0 {
            // The data of the images that were left out goes.
            do {
                let job = try await wait(for: try await post(Self.group(name, "/compact")))
                logged(job.status == "Succeeded" ? .info : .warning, text("ResRWMCompacted.Message", name, valueText("JobStatus", job.status)))
            } catch is CancellationError { throw CancellationError() } catch {
                logged(.warning, text("ResRWMCouldNotCompacted.Message", name, error.localizedDescription))
            }
        }
    }

    private func migrate(_ image: WdsInventory.Image, to path: String, _ label: String) async throws {
        var changes: [String: JSONValue] = ["name": .string(image.name ?? ""), "description": .string(image.description ?? ""), "enabled": .bool(image.enabled == true)]
        if let priority = image.priority, image.priorityDefaulted != true { changes["priority"] = .int(min(Int64(Int32.max), priority)) }
        try await session.client.send("PATCH", path, .json(changes))
        if let acl = image.acl, acl != .null { try await session.client.send("PUT", path + "/acl", .json(acl)) }
        var filters: [Filter] = []
        for filter in image.filters ?? [] {
            if let type = Self.imageFilterTypes.first(where: { isSame($0, filter.type) }) {
                if (filter.values ?? []).isEmpty { logged(.warning, text("ImageFilterHasNoValues.Message", label, filter.type)) } else {
                    filters.append(Filter(type: type, policy: filter.policy, values: filter.values))
                }
            } else {
                logged(.warning, text("SDSHasNoImageFilter.Message", label, filter.type))
            }
        }
        if !filters.isEmpty { try await session.client.send("PUT", path + "/filters", .json(filters)) }
        let extras = (image.hasUnattend == true ? [text("UnattendFile.Label")] : []) + (filters.isEmpty ? [] : [text("ImageFilterS.Label", filters.count.formatted())])
        let with = extras.isEmpty ? "" : text("With.Label", extras.count == 2 ? text("And.Label", extras[0], extras[1]) : extras[0])
        done(text("InstallImage.Message", image.name ?? "", label, with))
    }

    private func migrateBootImage() async throws {
        guard let boot = choices.bootImage else { return }
        logged(.info, text("ServerCopyingBootImage.Message", boot.fileName ?? "", boot.architecture ?? ""))
        let job = try await post("api/server/wds/boot-image", .object(["architecture": .string(boot.architecture ?? ""), "fileName": .string(boot.fileName ?? "")]))
        try mustSucceed(await wait(for: job) { show($0) }) { text("CopyJobEndedStatus.Message", $0) }
        done(text("BootImageNowSDSBoot.Message", boot.name ?? ""))
    }

    // MARK: Drivers

    private static let imageFilterTypes = ["Manufacturer", "Model", "ChassisType", "BiosVendor", "BiosVersion", "Uuid"]
    private static let driverFilterTypes = ["Manufacturer", "Model", "ChassisType", "BiosVendor", "BiosVersion", "InstallImage", "OsVersion", "OsEdition", "OsLanguage"]

    private func knownDriverGroups() async throws -> [String] {
        if let driverGroups { return driverGroups }
        let names = try await session.driverGroups().map(\.name)
        driverGroups = names
        return names
    }

    private func migrateDriverGroups() async throws {
        for group in choices.driverGroups {
            try check()
            if try await knownDriverGroups().contains(where: { isSame($0, group.name) }) {
                skipped(text("DriverGroupAlreadyExistsSDS.Message", group.name))
                continue
            }
            try await attempt(text("DriverGroup.Label", group.name)) {
                var fields = Session.DriverGroupFields()
                (fields.name, fields.isEnabled, fields.applicability) = (group.name, group.enabled != false, group.sdsApplicability)
                fields.filters = (group.filters ?? []).compactMap { driverFilter($0, of: group.name) }
                try await session.createDriverGroup(fields)
                driverGroups?.append(group.name)
                done(text("DriverGroupFilterS.Message", group.name, fields.filters.count.formatted()))
            }
        }
    }

    /// The same filter for SDS, or nil when there is none.
    private func driverFilter(_ filter: Filter, of group: String) -> Filter? {
        guard let type = Self.driverFilterTypes.first(where: { isSame($0, filter.type) }) else {
            logged(.warning, text("DriverGroupSDSHasNo.Message", group, filter.type))
            return nil
        }
        guard filter.policy == "Include" || filter.policy == "Exclude" else {
            logged(.warning, text("DriverGroupFilterUsesWDS.Message", group, filter.type, filter.policy ?? ""))
            return nil
        }
        var values = filter.values ?? []
        if type == "InstallImage" { // WDS names images by id, SDS by name
            let images = (inventory.imageGroups ?? []).flatMap { $0.images ?? [] }
            var names: [String] = []
            for id in values {
                if let name = images.last(where: { isSame($0.id?.description, id) })?.name, !name.isEmpty {
                    if !names.contains(where: { isSame($0, name) }) { names.append(name) }
                } else {
                    logged(.warning, text("DriverGroupInstallImageFilter.Message", group, id))
                }
            }
            values = names
        }
        if values.isEmpty {
            logged(.warning, text("DriverGroupFilterHasNo.Message", group, filter.type))
            return nil
        }
        return Filter(type: type, policy: filter.policy, values: values)
    }

    private func migrateDriverPackages() async throws {
        let known = try await knownDriverGroups(), existing = try await session.drivers()
        for (index, package) in choices.driverPackages.enumerated() {
            try check()
            show(Double(index) / Double(choices.driverPackages.count))
            let name = package.name ?? "", path = package.infPath ?? ""
            try await attempt(text("DriverPackage.Label", name)) {
                let architecture = Self.architecture(package.architecture), inf = path.split { $0 == "\\" || $0 == "/" }.last.map(String.init) ?? ""
                let groups = (package.groups ?? []).filter { group in known.contains { isSame($0, group) } }, list = groups.joined(separator: ", ")
                let same = existing.first { isSame($0.infName, inf) && isSame($0.version, package.version) && isSame($0.architecture, architecture) }
                if let same {
                    for group in groups { try await session.add([same], to: group) }
                    skipped(text("DriverPackageAlreadySDS.Message", name, groups.isEmpty ? "" : text("Added.Label", list)))
                    return
                }
                let job = try await session.addDrivers(from: .server(path), architectures: architecture.map { [$0] }, groups: groups, isEnabled: package.enabled != false)
                try mustSucceed(await wait(for: job, canStop: true)) { text("ImportJobEndedStatus.Message", $0) }
                done(text("DriverPackage.Message", name, groups.isEmpty ? "" : text("In.Label", list)))
            }
        }
    }

    // MARK: Clients

    private func migrateClients() async throws {
        let existing = try await session.computers()
        for client in choices.clients {
            try check()
            let name = (client.name ?? "").trimmingCharacters(in: .whitespaces), device = client.deviceId ?? "", label = text("Device.Label", name, device)
            let mac = Input.mac(device.filter { !"{}".contains($0) }), guid = Input.guid(device)
            if name.isEmpty || mac == nil && guid == nil {
                skipped(text("NoNameNoMACAddress.Message", label))
                continue
            }
            let isKnown = existing.contains { other in
                isSame(other.name, name) || mac != nil && Input.mac(other.macAddress ?? "") == mac || guid != nil && Input.guid(other.smbiosGuid ?? "") == guid
            }
            if isKnown {
                skipped(text("AlreadyKnownComputerSDS.Message", label))
                continue
            }
            if client.unattendXml == nil, let file = client.unattendFile, file.orNull != .null { logged(.warning, text("ClientUnattendFileCouldNot.Message", label, file)) }
            func value(_ text: String?) -> JSONValue { (text ?? "").orNull }
            let body: [String: JSONValue] = [
                "name": .string(name), "macAddress": value(mac), "smbiosGuid": value(guid?.lowercased()), "description": "Migrated from WDS", "joinDomain": .bool(client.joinDomain != false),
                "imageGroup": value(client.group), "clientUnattend": value(client.unattendXml), "domain": value(client.domain), "organizationalUnit": value(client.organizationalUnit),
                "user": value(client.user), "joinRights": value(client.joinRights), "referralServer": value(client.referralServer),
                "bootProgram": value(client.bootProgram), "bootImagePath": value(client.bootImagePath)]
            try await attempt(label) {
                try await session.client.send("POST", "api/computers", .json(body))
                done(label + ".")
            }
        }
    }

    private func migrateTransmissions() async throws {
        let images = try await session.allImages()
        for transmission in choices.transmissions {
            try check()
            let label = text("Transmission.Label", transmission.name ?? "")
            guard let image = images.first(where: { isSame($0.groupName, transmission.imageGroup) && isSame($0.fileName, transmission.fileName) }) else {
                skipped(text("ImageNotSDS.Message", label, transmission.imageGroup ?? "", transmission.fileName ?? ""))
                continue
            }
            let start = transmission.startTime.flatMap { Date(server: $0) }
            let body: [String: JSONValue] = [
                "name": .string(transmission.name ?? ""), "installImageId": JSONValue(image.id), "type": .string(transmission.type ?? ""),
                "startClientThreshold": transmission.clientThreshold.map { .int($0) } ?? .null, "startTimeUtc": start.map { .string($0.ISO8601Format()) } ?? .null]
            try await attempt(label) {
                try await session.client.send("POST", "api/multicast", .json(body))
                done(label + ".")
            }
        }
    }

    private func stopWds() async throws {
        struct Answer: Decodable { var pxeServerRestarted: Bool?, warning: String? }
        try await attempt(text("StoppingWDSService.Label")) {
            let answer: Answer = try session.client.decode(await session.client.send("POST", "api/server/wds/stop", timeout: 300))
            done(text("WDSServiceStoppedDisabledWDS.Message"))
            if answer.pxeServerRestarted == true { done(text("SharpPXEServiceWasRestartedCan.Message")) }
            if let warning = answer.warning, !warning.isEmpty {
                summary.failed += 1
                logged(.error, text("RestartingSharpPXEServiceRestartHand.Message") + ": " + warning)
            }
        }
    }
}
