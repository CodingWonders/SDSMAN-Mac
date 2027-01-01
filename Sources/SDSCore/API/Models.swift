// SPDX-License-Identifier: GPL-3.0-or-later
// What the server sends. Servers of other versions may leave fields out or add new ones, so everything
// except what identifies an item is optional, and values from a fixed list stay strings.
import Foundation

/// The identifier of an item: a number for some kinds, a text for others.
public struct ItemID: Codable, Hashable, Sendable, CustomStringConvertible {
    public let description: String
    private let isNumber: Bool

    public init(_ text: String) {
        description = text
        isNumber = false
    }
    public init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let number = try? value.decode(Int64.self) {
            description = String(number)
            isNumber = true
        } else {
            description = try value.decode(String.self)
            isNumber = false
        }
    }
    public func encode(to encoder: any Encoder) throws {
        var value = encoder.singleValueContainer()
        if isNumber, let number = Int64(description) { try value.encode(number) } else { try value.encode(description) }
    }
}

public struct Account: Codable, Hashable, Sendable {
    public var name: String?
    public var role: String?
    public var isAdmin: Bool?
    public var isReader: Bool?
    public var signedIn: Bool?
}

public struct ServerInfo: Codable, Hashable, Sendable {
    public struct Shares: Codable, Hashable, Sendable { public var images: String?, drivers: String? }
    public struct Counts: Codable, Hashable, Sendable {
        public var imageGroups: Int?, images: Int?, driverPackages: Int?, driverGroups: Int?
        public var computers: Int?, pendingDevices: Int?, multicastTransmissions: Int?
    }
    public var server: String?
    public var version: String?
    public var root: String?
    public var shares: Shares?
    public var dataDirectory: String?
    public var activeDirectory: Bool?
    public var counts: Counts?
}

/// Which computers get an image or the packages of a driver group.
public struct Filter: Codable, Hashable, Sendable {
    public var type: String
    public var policy: String?
    public var values: [String]?
    public init(type: String, policy: String?, values: [String]?) {
        (self.type, self.policy, self.values) = (type, policy, values)
    }
}

public struct ImageGroup: Codable, Hashable, Identifiable, Sendable {
    public var id: ItemID
    public var name: String
    public var description: String?
    public var imageCount: Int?
    public var resourceFileBytes: Int64?
    public var uncPath: String?
    public var createdUtc: Date?, modifiedUtc: Date?
}

public struct InstallImage: Codable, Hashable, Identifiable, Sendable {
    public var id: ItemID
    public var groupName: String?
    public var fileName: String?
    public var name: String
    public var description: String?
    public var architecture: String?, productName: String?, editionId: String?, version: String?, hal: String?
    public var languages: [String]?, defaultLanguage: String?
    public var totalBytes: Int64?
    public var priority: Int64?
    public var enabled: Bool?
    public var filters: [Filter]?
    public var hasUnattend: Bool?, unattendUnc: String?
    public var status: String?, statusMessage: String?
    public var createdUtc: Date?, modifiedUtc: Date?
}

public struct DriverPackage: Codable, Hashable, Identifiable, Sendable {
    public struct HardwareID: Codable, Hashable, Sendable { public var hardwareId: String, description: String? }
    public var id: ItemID
    public var displayName: String?
    public var infName: String?, folderName: String?, catalogFile: String?, uncPath: String?
    public var provider: String?, className: String?, classGuid: String?
    public var version: String?
    public var driverDate: String? // a day, not a moment
    public var architecture: String?
    public var signed: Bool?, bootCritical: Bool?, enabled: Bool?
    public var sizeBytes: Int64?
    public var importedUtc: Date?
    public var groups: [String]?
    public var hardwareIds: [HardwareID]?, hardwareIdCount: Int?
}

public struct DriverGroup: Codable, Hashable, Identifiable, Sendable {
    public var id: ItemID
    public var name: String
    public var description: String?
    public var enabled: Bool?
    public var applicability: String?
    public var filters: [Filter]?
    public var packageCount: Int?
    public var createdUtc: Date?
}

public struct Computer: Codable, Hashable, Identifiable, Sendable {
    public var id: ItemID
    public var name: String?
    public var macAddress: String?, smbiosGuid: String?
    public var architecture: String?
    public var description: String?
    public var joinDomain: Bool?, joinRights: String?, domain: String?, organizationalUnit: String?, user: String?
    public var referralServer: String?, bootProgram: String?, bootImagePath: String?
    public var imageGroup: String?, installImageId: ItemID?
    public var hasClientUnattend: Bool?
    public var origin: String?
    public var directorySync: String?, directoryError: String?, distinguishedName: String?
    public var createdUtc: Date?, modifiedUtc: Date?, lastSeenUtc: Date?
}

public struct PendingDevice: Codable, Hashable, Identifiable, Sendable {
    public var requestId: ItemID
    public var status: String?
    public var macAddress: String?, smbiosGuid: String?, architecture: String?, ipAddress: String?
    public var reportedName: String?, message: String?
    public var computerId: ItemID?
    public var decidedBy: String?, decidedUtc: Date?
    public var firstSeenUtc: Date?, lastSeenUtc: Date?
    public var id: ItemID { requestId }
}

public struct Job: Codable, Hashable, Identifiable, Sendable {
    public var id: ItemID
    public var type: String?
    public var description: String?
    public var status: String?
    public var progress: Double?
    public var stage: String?
    public var requestedBy: String?
    public var error: String?
    public var resultJson: String?
    public var createdUtc: Date?, startedUtc: Date?, completedUtc: Date?
}

public struct ClientLogEntry: Codable, Hashable, Identifiable, Sendable {
    public var id: ItemID
    public var timestampUtc: Date?
    public var level: String?, event: String?, message: String?
    public var phase: String?, imageName: String?
    public var computerName: String?, macAddress: String?, ipAddress: String?
}

public struct Transmission: Codable, Hashable, Identifiable, Sendable {
    public var id: ItemID
    public var name: String?
    public var installImageId: ItemID?
    public var imageName: String?, imageGroup: String?
    public var type: String?, state: String?
    public var startClientThreshold: Int?, startTimeUtc: Date?
    public var connectedClients: Int?
    public var lastError: String?
    public var createdUtc: Date?, activatedUtc: Date?
    public var session: MulticastSession?
    public var clients: [MulticastClient]?
}

public struct MulticastSession: Codable, Hashable, Sendable {
    public struct Stream: Codable, Hashable, Sendable { public var index: Int?, address: String?, port: Int?, rateKBps: Double? }
    public var sessionId: ItemID?
    public var fileLength: Int64?, totalBlocks: Int64?, blockSize: Int64?
    public var sha256: String?
    public var fallbackToUnicast: Bool?
    public var streams: [Stream]?
}

public struct MulticastClient: Codable, Hashable, Identifiable, Sendable {
    public var id: ItemID
    public var macAddress: String?, ipAddress: String?, computerName: String?
    public var percentComplete: Double?, stream: Int?
    public var joinedUtc: Date?, leftUtc: Date?
    public var disconnectReason: String?
}

extension JSONDecoder {
    /// Reads the times of the server, which have up to seven digits after the second.
    static var sds: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer()
            let text = try value.decode(String.self)
            guard let date = Date(server: text) else { throw DecodingError.dataCorruptedError(in: value, debugDescription: "Not a time: \(text)") }
            return date
        }
        return decoder
    }
}

/// Everything about an item, as the server names it.
public struct RawItem: Sendable {
    public let values: [(name: String, text: String)], json: String

    public init(_ item: some Encodable) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = (try? encoder.encode(item)) ?? Data()
        json = String(decoding: data, as: UTF8.self)
        guard case .object(let members)? = try? JSONDecoder().decode(JSONValue.self, from: data) else { values = []; return }
        values = members.sorted { $0.key < $1.key }.map { ($0.key, $0.value.lines().joined(separator: "\n")) }
    }
}

extension Date {
    init?(server text: String) {
        guard let match = text.wholeMatch(of: /(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(\.\d+)?(Z|[+-]\d\d:\d\d)?/) else { return nil }
        let (_, base, fraction, zone) = match.output
        guard let whole = try? Date(base + (zone ?? "Z"), strategy: .iso8601) else { return nil }
        self = whole + (fraction.flatMap { Double("0" + $0) } ?? 0)
    }
}
