// SPDX-License-Identifier: GPL-3.0-or-later
// What a Windows Deployment Services server next to the SDS server has.
import Foundation

public struct WdsStatus: Decodable, Sendable { public var installed: Bool?, running: Bool? }

public struct WdsInventory: Decodable, Sendable {
    public struct Image: Decodable, Hashable, Sendable {
        public var id: ItemID?, fileName: String?, name: String?, description: String?, architecture: String?
        public var enabled: Bool?, priority: Int64?, priorityDefaulted: Bool?, hasUnattend: Bool?
        public var filters: [Filter]?, acl: JSONValue?
    }
    public struct ImageGroup: Decodable, Hashable, Sendable {
        public var name: String, bytes: Int64?, acl: JSONValue?, images: [Image]?
    }
    public struct BootImage: Decodable, Hashable, Sendable {
        public var name: String?, fileName: String?, architecture: String?, priority: Int64?, enabled: Bool?, size: Int64?
    }
    public struct DriverGroup: Decodable, Hashable, Sendable {
        public var name: String, enabled: Bool?, applicability: String?, packageIds: [ItemID]?, filters: [Filter]?
        /// SDS knows two kinds.
        public var sdsApplicability: String { applicability?.lowercased() == "all" ? "All" : "Matching" }
    }
    public struct DriverPackage: Decodable, Hashable, Sendable {
        public var name: String?, infPath: String?, enabled: Bool?, architecture: String?, className: String?, provider: String?, version: String?, groups: [String]?
    }
    public struct Client: Decodable, Hashable, Sendable {
        public var deviceId: String?, name: String?, group: String?, unattendXml: String?, unattendFile: String?, joinDomain: Bool?
        public var domain: String?, organizationalUnit: String?, user: String?, joinRights: String?, referralServer: String?, bootProgram: String?, bootImagePath: String?
    }
    public struct Transmission: Decodable, Hashable, Sendable {
        public var name: String?, imageGroup: String?, fileName: String?, type: String?, clientThreshold: Int64?, startTime: String?
    }

    public var settings: [String: JSONValue]?, clientUnattend: [String: String?]?
    public var imageGroups: [ImageGroup]?, bootImages: [BootImage]?, driverGroups: [DriverGroup]?, driverPackages: [DriverPackage]?
    public var clients: [Client]?, transmissions: [Transmission]?, warnings: [String]?

    /// The names of the files for clients, as WDS has them: one for BIOS and one for UEFI.
    public var unattendNames: [String] { (clientUnattend ?? [:]).filter { $0.value != nil }.keys.sorted() }

    /// Those that are in use come first.
    public var sortedBootImages: [BootImage] {
        (bootImages ?? []).enumerated().sorted { a, b in
            let (x, y) = (a.element, b.element)
            if (x.enabled == true) != (y.enabled == true) { return x.enabled == true }
            if (x.priority ?? 0) != (y.priority ?? 0) { return (x.priority ?? 0) < (y.priority ?? 0) }
            let order = (x.name ?? "").caseInsensitiveCompare(y.name ?? "")
            return order == .orderedSame ? a.offset < b.offset : order == .orderedAscending
        }.map(\.element)
    }
}

/// What the user wants to bring over.
public struct WdsChoices: Sendable {
    public struct ImageGroup: Sendable {
        public var group: WdsInventory.ImageGroup, images: [WdsInventory.Image]
        public init(_ group: WdsInventory.ImageGroup, images: [WdsInventory.Image]) { (self.group, self.images) = (group, images) }
    }
    public var settings = false, unattend = false, stopWds = false
    public var imageGroups: [ImageGroup] = [], bootImage: WdsInventory.BootImage?
    public var driverGroups: [WdsInventory.DriverGroup] = [], driverPackages: [WdsInventory.DriverPackage] = []
    public var clients: [WdsInventory.Client] = [], transmissions: [WdsInventory.Transmission] = []
    public init() {}

    /// What will happen, line by line.
    public func summary(of inventory: WdsInventory) -> String {
        func text(_ key: String, _ arguments: String...) -> String { Localizer.current?.text("WdsMigrationWizard", key, arguments) ?? key }
        var lines = [settings ? text("ReplaceSDSServerSettingsWDS.Message") : text("KeepSDSServerSettings.Message")]
        if unattend { lines.append(text("SetClientUnattendFiles.Message", inventory.unattendNames.joined(separator: ", "))) }
        if !imageGroups.isEmpty {
            lines.append(text("CopyImageGroupSInstall.Message", imageGroups.count.formatted(), imageGroups.reduce(0) { $0 + $1.images.count }.formatted(),
                              Format.bytes(imageGroups.reduce(0) { $0 + ($1.group.bytes ?? 0) })))
            for chosen in imageGroups {
                let names = chosen.images.map { image in
                    let filters = WdsMigrator.describe(image.filters)
                    return (image.name ?? "") + (filters.isEmpty ? "" : " (\(filters))")
                }
                lines.append("      \(chosen.group.name): \(names.joined(separator: ", "))")
            }
        }
        lines.append(bootImage.map { text("MakeSDSBootImage.Message", $0.name ?? "") } ?? text("KeepSDSBootImage.Message"))
        if !driverGroups.isEmpty { lines.append(text("CreateDriverGroupSTheir.Message", driverGroups.count.formatted(), driverGroups.map(\.name).joined(separator: ", "))) }
        if !driverPackages.isEmpty { lines.append(text("ImportDriverPackageSInto.Message", driverPackages.count.formatted())) }
        if !clients.isEmpty { lines.append(text("AddPrestagedDeviceSAs.Message", clients.count.formatted())) }
        if !transmissions.isEmpty { lines.append(text("CreateMulticastTransmissionS.Message", transmissions.count.formatted())) }
        if stopWds { lines.append(text("StopWDSServiceSetDisabled.Message")) }
        return lines.joined(separator: "\n")
    }
}

extension Session {
    /// Nil when the server is too old to know about WDS.
    public func wdsStatus() async throws -> WdsStatus? {
        do {
            let status: WdsStatus = try await client.get("api/server/wds")
            return status.installed == nil && status.running == nil ? nil : status
        } catch let error as SDSError where error.kind == .status(404) { return nil }
    }
    /// This can take minutes.
    public func wdsInventory() async throws -> WdsInventory {
        try client.decode(await client.send("GET", "api/server/wds/inventory", timeout: 300))
    }
}
