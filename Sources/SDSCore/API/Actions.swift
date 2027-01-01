// SPDX-License-Identifier: GPL-3.0-or-later
// What changes something on the server. Fields without a value are sent as null, like the other clients do.
import Foundation
import Network
import Synchronization

extension String {
    /// Without spaces around it, or null when nothing is left.
    public var orNull: JSONValue {
        let text = trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? .null : .string(text)
    }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByNilLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(nilLiteral: ()) { self = .null }
    /// An identifier in the form that the server gave it.
    public init(_ id: ItemID?) { self = id.map { id in Int64(id.description).map { .int($0) } ?? .string(id.description) } ?? .null }
}

public struct AccessList: Codable, Hashable, Sendable {
    public struct Entry: Codable, Hashable, Sendable, Identifiable {
        public var identity: String, access: String, allow: Bool, inherited: Bool?
        public let id = UUID()
        private enum CodingKeys: CodingKey { case identity, access, allow, inherited }
        public init(identity: String = "", access: String = "Read", allow: Bool = true) {
            (self.identity, self.access, self.allow) = (identity, access, allow)
        }
    }
    public var inheritFromParent: Bool?
    public var entries: [Entry]?

    /// What is sent back: the inherited entries come from the parent folder.
    var body: JSONValue {
        let own = (entries ?? []).filter { $0.inherited != true && $0.identity.orNull != .null }
        return .object(["inheritFromParent": .bool(inheritFromParent == true),
                        "entries": .array(own.map { .object(["identity": $0.identity.orNull, "access": .string($0.access), "allow": .bool($0.allow)]) })])
    }
}

/// An image inside a WIM file.
public struct FoundImage: Codable, Hashable, Sendable, Identifiable {
    public var index: Int
    public var name: String?, description: String?, architecture: String?, version: String?
    public var languages: [String]?, totalBytes: Int64?
    public var id: Int { index }
    public var title: String { name.flatMap { $0.isEmpty ? nil : $0 } ?? tr("ImageAddWizard", "Image.Label", String(index)) }
}

/// Where the server gets a file from.
public enum FileSource: Hashable, Sendable {
    case server(String), upload(String)
    var path: JSONValue { if case .server(let path) = self { .string(path) } else { .null } }
    var query: String { if case .upload(let id) = self { Session.query(["uploadId": id]) } else { "" } }
}

/// What an export reports in its result.
public struct ExportResult: Decodable, Sendable { public var path: String?, name: String?, staged: Bool? }

extension Job {
    public func result<T: Decodable>(as type: T.Type = T.self) -> T? {
        resultJson.flatMap { try? JSONDecoder.sds.decode(T.self, from: Data($0.utf8)) }
    }
    /// The exported image waits on the server to be downloaded.
    public var hasFile: Bool { type == "ExportImage" && status == "Succeeded" && result(as: ExportResult.self)?.staged == true }

    /// The result as lines of text.
    public var resultText: String {
        guard let value = result(as: JSONValue.self) else { return resultJson ?? "" }
        return value.lines().joined(separator: "\n")
    }
}

extension JSONValue {
    /// Values as text, with those inside others indented.
    func lines(_ name: String = "", _ indent: String = "") -> [String] {
        let prefix = indent + (name.isEmpty ? "" : name + ": ")
        switch self {
        case .null: return []
        case .bool(let flag): return [prefix + (flag ? "✓" : "—")]
        case .array(let items) where items.isEmpty: return []
        case .array(let items): return (name.isEmpty ? [] : [prefix]) + items.flatMap { $0.lines("", name.isEmpty ? indent : indent + "  ") }
        case .object(let members): return (name.isEmpty ? [] : [prefix]) + members.sorted { $0.key < $1.key }.flatMap { $0.value.lines($0.key, name.isEmpty ? indent : indent + "  ") }
        default: return [prefix + text]
        }
    }
}

extension Session {
    private func path(_ parts: String...) -> String { "api/" + parts.map(RestClient.segment).joined(separator: "/") }
    private func post<T: Decodable>(_ path: String, _ body: JSONValue? = nil) async throws -> T {
        try client.decode(await client.send("POST", path, body.map { .json($0) }))
    }

    // MARK: Files

    public func upload(_ file: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        struct Sent: Decodable { var uploadId: String }
        let answer = try await client.upload(file, to: "api/uploads" + Self.query(["fileName": file.lastPathComponent]), progress: progress)
        return try client.decode(answer, as: Sent.self).uploadId
    }
    /// Deletes an upload that nothing used. The server also cleans up by itself, so failing is fine.
    public func discardUpload(_ id: String) async { _ = try? await client.send("DELETE", path("uploads", id)) }

    private func setUnattend(_ path: String, _ xml: String?) async throws {
        if let xml {
            try await client.send("PUT", path, .xml(xml))
        } else {
            do { try await client.send("DELETE", path) } catch let error as SDSError where error.kind == .status(404) {}
        }
    }
    private func unattend(_ path: String) async throws -> String? {
        do { return String(decoding: try await client.send("GET", path), as: UTF8.self) } catch let error as SDSError where error.kind == .status(404) { return nil }
    }

    // MARK: Image groups

    public func createImageGroup(_ name: String, description: String) async throws {
        try await client.send("POST", "api/image-groups", .json(["name": name.orNull, "description": description.orNull] as [String: JSONValue]))
    }
    /// Only a changed name renames; an empty description clears it.
    public func edit(_ group: ImageGroup, name: String, description: String) async throws {
        let body: [String: JSONValue] = ["name": name == group.name ? nil : .string(name), "description": .string(description)]
        try await client.send("PATCH", path("image-groups", group.name), .json(body))
    }
    public func delete(_ group: ImageGroup, withImages: Bool) async throws {
        try await client.send("DELETE", path("image-groups", group.name) + Self.query(["force": withImages ? "true" : nil]))
    }
    public func compact(_ group: ImageGroup) async throws -> Job { try await post(path("image-groups", group.name, "compact")) }

    public func accessList(of group: ImageGroup) async throws -> AccessList { try await client.get(path("image-groups", group.name, "acl")) }
    public func accessList(of image: InstallImage) async throws -> AccessList { try await client.get(path("images", image.id.description, "acl")) }
    public func set(_ list: AccessList, of group: ImageGroup) async throws { try await client.send("PUT", path("image-groups", group.name, "acl"), .json(list.body)) }
    public func set(_ list: AccessList, of image: InstallImage) async throws { try await client.send("PUT", path("images", image.id.description, "acl"), .json(list.body)) }

    // MARK: Images

    public func allImages() async throws -> [InstallImage] { try await client.get("api/images") }
    /// The images in a file. The server reads all of it, which takes a while.
    public func inspect(_ source: FileSource) async throws -> [FoundImage] {
        let body: JSONValue = .object(["sourcePath": source.path])
        return try client.decode(await client.send("POST", "api/images/inspect" + source.query, .json(body), timeout: 300))
    }

    public struct NewImages: Sendable {
        public var indexes: [Int] = []
        public var fileName = "", name = "", description = "", priority: Int64?
        public var isEnabled = true, unattend: String?
        public init() {}
    }
    public func add(_ images: NewImages, from source: FileSource, to group: String) async throws -> Job {
        try await post(path("image-groups", group, "images") + source.query, .object([
            "fileName": images.fileName.orNull, "name": images.name.orNull, "description": images.description.orNull,
            "priority": images.priority.map { .int($0) } ?? .null, "enabled": .bool(images.isEnabled), "unattendXml": (images.unattend ?? "").orNull,
            "indexes": .array(images.indexes.map { .int(Int64($0)) }), "sourcePath": source.path]))
    }
    public func enable(_ image: InstallImage, _ isEnabled: Bool) async throws {
        try await client.send("PATCH", path("images", image.id.description), .json(["enabled": isEnabled]))
    }
    public func edit(_ image: InstallImage, name: String, description: String, priority: Int64) async throws {
        try await client.send("PATCH", path("images", image.id.description),
                              .json(["name": .string(name), "description": .string(description), "priority": .int(priority)] as [String: JSONValue]))
    }
    public func setUnattend(_ xml: String?, of image: InstallImage) async throws { try await setUnattend(path("images", image.id.description, "unattend"), xml) }
    public func filters(of image: InstallImage) async throws -> [Filter] { try await client.get(path("images", image.id.description, "filters")) }
    public func set(_ filters: [Filter], of image: InstallImage) async throws {
        try await client.send("PUT", path("images", image.id.description, "filters"), .json(filters))
    }
    public func delete(_ image: InstallImage) async throws { try await client.send("DELETE", path("images", image.id.description)) }
    public func copy(_ image: InstallImage, to group: String, moves: Bool, name: String = "", fileName: String = "", description: String = "") async throws -> Job {
        try await post(path("images", image.id.description, moves ? "move" : "copy"),
                       .object(["targetGroup": .string(group), "fileName": fileName.orNull, "name": name.orNull, "description": description.orNull]))
    }
    /// - Parameter destination: A path on the server; without one, the file waits to be downloaded.
    public func export(_ image: InstallImage, to destination: String?, appends: Bool, name: String, description: String) async throws -> Job {
        try await post(path("images", image.id.description, "export"),
                       .object(["destinationPath": (destination ?? "").orNull, "append": .bool(destination != nil && appends), "name": name.orNull, "description": description.orNull]))
    }
    public func replace(_ image: InstallImage, from source: FileSource, index: Int64) async throws -> Job {
        try await post(path("images", image.id.description, "replace") + source.query, .object(["sourcePath": source.path, "index": .int(index)]))
    }

    // MARK: Jobs

    public func job(_ id: ItemID) async throws -> Job { try await client.get(path("jobs", id.description)) }
    public func downloadFile(of job: Job, to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await client.download(path("jobs", job.id.description, "file"), to: destination, progress: progress)
    }

    // MARK: Computers

    /// The fields of a computer. Saving replaces all of them.
    public struct ComputerFields: Equatable, Sendable {
        public var name = "", macAddress = "", smbiosGuid = "", architecture = "", description = ""
        public var joinsDomain = true, domain = "", organizationalUnit = "", user = "", joinRights = "JoinOnly"
        public var referralServer = "", bootProgram = "", bootImagePath = "", imageGroup = "", installImage: ItemID?
        public var unattend: String?
        public init() {}
        public init(_ c: Computer) {
            (name, macAddress, smbiosGuid) = (c.name ?? "", c.macAddress ?? "", c.smbiosGuid ?? "")
            (architecture, description) = (c.architecture ?? "", c.description ?? "")
            (joinsDomain, domain, organizationalUnit) = (c.joinDomain == true, c.domain ?? "", c.organizationalUnit ?? "")
            (user, joinRights) = (c.user ?? "", c.joinRights ?? "JoinOnly")
            (referralServer, bootProgram, bootImagePath) = (c.referralServer ?? "", c.bootProgram ?? "", c.bootImagePath ?? "")
            (imageGroup, installImage) = (c.imageGroup ?? "", c.installImageId)
        }
        var body: JSONValue {
            .object(["name": name.orNull, "macAddress": macAddress.orNull, "smbiosGuid": smbiosGuid.orNull, "architecture": architecture.orNull, "description": description.orNull,
                     "joinDomain": .bool(joinsDomain), "domain": domain.orNull, "organizationalUnit": organizationalUnit.orNull, "user": user.orNull, "joinRights": .string(joinRights),
                     "referralServer": referralServer.orNull, "bootProgram": bootProgram.orNull, "bootImagePath": bootImagePath.orNull,
                     "imageGroup": imageGroup.orNull, "installImageId": JSONValue(installImage), "clientUnattend": (unattend ?? "").orNull])
        }
    }
    public func add(_ fields: ComputerFields) async throws -> Computer {
        var fields = fields
        if !fields.joinsDomain { fields.domain = "" }
        return try await post("api/computers", fields.body)
    }
    public func save(_ fields: ComputerFields, of computer: Computer) async throws {
        try await client.send("PUT", path("computers", computer.id.description), .json(fields.body))
    }
    public func unattend(of computer: Computer) async throws -> String? { try await unattend(path("computers", computer.id.description, "unattend")) }
    public func delete(_ computer: Computer, fromDirectory: Bool) async throws {
        try await client.send("DELETE", path("computers", computer.id.description) + Self.query(["deleteFromDirectory": fromDirectory ? "true" : nil]))
    }
    public func synchronize(_ computer: Computer) async throws {
        let answer: Computer = try await post(path("computers", computer.id.description, "sync"))
        if answer.directorySync == "Failed" { throw SDSError(tr("ComputersPage", "ActiveDirectorySynchronizationFailed.Label", answer.directoryError ?? "")) }
    }

    /// Whether another computer has the name or the addresses already, and what does not fit.
    public func check(_ fields: ComputerFields) async throws {
        func refuse(_ key: String, _ other: String = "") -> SDSError { SDSError(tr("ComputerAddWizard", key, other)) }
        let name = fields.name.trimmingCharacters(in: .whitespaces)
        if let problem = Input.problem(withComputerName: name) { throw SDSError(problem) }
        let mac = Input.mac(fields.macAddress), guid = Input.guid(fields.smbiosGuid)
        if fields.macAddress.orNull != .null, mac == nil { throw refuse("MACAddressMustHave12.Message") }
        if fields.smbiosGuid.orNull != .null {
            guard let guid else { throw refuse("SMBIOSGUIDMustLookLike.Message") }
            // Firmware reports these when it has no GUID; the server ignores them.
            let digits = Set(guid).subtracting(["-"])
            if digits == ["0"] || digits == ["F"] { throw refuse("SMBIOSGUIDDoesNotIdentify.Message") }
        }
        if mac == nil, guid == nil { throw refuse("EnterMACAddressSMBIOSGUID.Message") }
        for other in try await computers() {
            let otherName = other.name ?? ""
            if otherName.caseInsensitiveCompare(name) == .orderedSame { throw refuse("SDSAlreadyHasComputerNamed.Message", otherName) }
            if let mac, Input.mac(other.macAddress ?? "") == mac { throw refuse("AlreadyUsesMACAddress.Message", otherName) }
            if let guid, Input.guid(other.smbiosGuid ?? "") == guid { throw refuse("AlreadyUsesSMBIOSGUID.Message", otherName) }
        }
    }

    // MARK: Pending devices

    public struct Approval: Sendable {
        public var name = "", user = "", message = "", joinRights = "", joinsDomain: Bool?
        public var domain = "", organizationalUnit = "", referralServer = "", bootProgram = "", bootImagePath = "", imageGroup = ""
        public init() {}
        var body: JSONValue {
            .object(["name": name.orNull, "user": user.orNull, "joinRights": joinRights.orNull, "joinDomain": joinsDomain.map { .bool($0) } ?? .null,
                     "domain": domain.orNull, "organizationalUnit": organizationalUnit.orNull, "referralServer": referralServer.orNull, "bootProgram": bootProgram.orNull,
                     "bootImagePath": bootImagePath.orNull, "imageGroup": imageGroup.orNull, "message": message.orNull])
        }
    }
    public func approve(_ device: PendingDevice, _ approval: Approval) async throws {
        try await client.send("POST", path("pending-devices", device.requestId.description, "approve"), .json(approval.body))
    }
    /// Gives the number of approved devices.
    public func approveAll(_ approval: Approval) async throws -> Int {
        try await (post("api/pending-devices/approve-all", approval.body) as [JSONValue]).count
    }
    public func reject(_ device: PendingDevice, message: String) async throws {
        try await client.send("POST", path("pending-devices", device.requestId.description, "reject"), .json(["message": message.orNull]))
    }
    public func delete(_ device: PendingDevice) async throws { try await client.send("DELETE", path("pending-devices", device.requestId.description)) }
    /// All records with a status, or simply all. Gives their number when the server tells it.
    public func deleteDeviceRecords(status: String) async throws -> Int? {
        struct Answer: Decodable { var deleted: Int? }
        let data = try await client.send("DELETE", "api/pending-devices" + Self.query(["status": status]))
        return data.isEmpty ? nil : try client.decode(data, as: Answer.self).deleted
    }

    // MARK: Multicast

    public func createTransmission(name: String, image: ItemID, isScheduled: Bool, clients: Int, start: Date?) async throws {
        try await client.send("POST", "api/multicast", .json(.object([
            "name": name.orNull, "installImageId": JSONValue(image), "type": .string(isScheduled ? "ScheduledCast" : "AutoCast"),
            "startClientThreshold": isScheduled && clients > 0 ? .int(Int64(clients)) : .null,
            "startTimeUtc": isScheduled ? start.map { .string($0.ISO8601Format()) } ?? .null : .null]) as JSONValue))
    }
    public func start(_ transmission: Transmission) async throws {
        let answer: Transmission = try await post(path("multicast", transmission.id.description, "start"))
        if let error = answer.lastError, !error.isEmpty { throw SDSError(error) }
    }
    public func stop(_ transmission: Transmission) async throws { try await client.send("POST", path("multicast", transmission.id.description, "stop")) }
    public func delete(_ transmission: Transmission) async throws { try await client.send("DELETE", path("multicast", transmission.id.description)) }
    public func disconnect(_ member: MulticastClient, from transmission: Transmission) async throws {
        try await client.send("DELETE", path("multicast", transmission.id.description, "clients", member.id.description))
    }

    // MARK: Server

    /// Saves only what was changed: the rest is what the server has now, which another administrator may have edited meanwhile.
    public func saveSettings(_ changes: [String: JSONValue]) async throws {
        let now = try await settings()
        try await client.send("PUT", "api/server/settings", .json(now.values.merging(changes) { $1 }))
    }
    public func setClientUnattend(_ xml: String?, for architecture: String) async throws { try await setUnattend(path("server", "client-unattend", architecture), xml) }

    public var webConsole: URL? {
        var address = URLComponents()
        (address.scheme, address.host, address.port) = ("http", endpoint.host, 8351)
        return address.url
    }
    /// Whether something listens at the address of the web console.
    public func webConsoleAnswers() async -> Bool {
        let host = endpoint.host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let connection = NWConnection(host: NWEndpoint.Host(host), port: 8351, using: .tcp)
        let isOpen = Mutex(true)
        return await withCheckedContinuation { waiting in
            let finish: @Sendable (Bool) -> Void = { answers in
                guard isOpen.withLock({ let was = $0; $0 = false; return was }) else { return }
                connection.cancel()
                waiting.resume(returning: answers)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .waiting, .cancelled: finish(false)
                default: break
                }
            }
            connection.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) { finish(false) }
        }
    }

    /// Compares the database with the folders, and gives the report.
    public func reconcile() async throws -> String {
        let answer: [String: JSONValue] = try client.decode(await client.send("POST", "api/server/reconcile", timeout: 600))
        let parts = [("ImageGroupsImported.Label", "groupsImported"), ("ImageGroupsRecreated.Label", "groupsRecreated"), ("ImagesImported.Label", "imagesImported"),
                     ("ImagesMissing.Label", "imagesMissing"), ("ImagesRestored.Label", "imagesRestored"), ("DriverPackagesImported.Label", "driversImported"),
                     ("DriverPackagesMissing.Label", "driversMissing"), ("DriverFoldersIgnored.Label", "driverFoldersIgnored"), ("Errors.Label", "errors")]
        return parts.flatMap { key, member -> [String] in
            guard case .array(let items) = answer[member] ?? .array([]) else { return [] }
            return ["\(tr("OverviewPage", key)): \(items.count)"] + items.map { "    " + $0.text }
        }.joined(separator: "\n")
    }
}
