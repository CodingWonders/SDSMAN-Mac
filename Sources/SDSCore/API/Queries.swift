// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

extension Session {
    /// "?a=b&c=d" of the values that are not empty.
    static func query(_ values: KeyValuePairs<String, String?>) -> String {
        let parts = values.compactMap { name, value in
            value.flatMap { $0.isEmpty ? nil : "\(name)=\(RestClient.segment($0))" }
        }
        return parts.isEmpty ? "" : "?" + parts.joined(separator: "&")
    }

    public func imageGroups() async throws -> [ImageGroup] { try await client.get("api/image-groups") }
    public func images(in group: String) async throws -> [InstallImage] { try await client.get("api/images" + Self.query(["group": group])) }
    public func driverGroups() async throws -> [DriverGroup] { try await client.get("api/driver-groups") }
    public func packages(in group: String) async throws -> [DriverPackage] {
        try await client.get("api/driver-groups/\(RestClient.segment(group))/packages")
    }
    public func computers(search: String = "") async throws -> [Computer] { try await client.get("api/computers" + Self.query(["search": search])) }
    public func pendingDevices(status: String = "") async throws -> [PendingDevice] { try await client.get("api/pending-devices" + Self.query(["status": status])) }
    public func jobs(_ count: Int = 100) async throws -> [Job] { try await client.get("api/jobs?take=\(count)") }
    public func transmissions() async throws -> [Transmission] { try await client.get("api/multicast") }
    /// With its clients, which the list does not always have.
    public func transmission(_ id: ItemID) async throws -> Transmission { try await client.get("api/multicast/" + RestClient.segment(id.description)) }
    public func settings() async throws -> ServerSettings { ServerSettings(try await client.get("api/server/settings")) }

    /// Whether clients of an architecture get an unattend file that has nothing to do with the computer.
    public func hasClientUnattend(_ architecture: String) async throws -> Bool {
        do {
            try await client.send("GET", "api/server/client-unattend/" + architecture)
            return true
        } catch let error as SDSError where error.kind == .status(404) {
            return false
        }
    }

    public struct DriverQuery: Hashable, Sendable {
        public var search = "", architecture = "", group = "", className = "", enabled = ""
        public init() {}
    }
    public func drivers(_ q: DriverQuery = .init()) async throws -> [DriverPackage] {
        try await client.get("api/drivers" + Self.query(["architecture": q.architecture, "class": q.className.trimmingCharacters(in: .whitespaces),
                                                          "group": q.group, "search": q.search, "enabled": q.enabled]))
    }

    public struct LogQuery: Hashable, Sendable {
        /// The first and the last day, both included.
        public var from: Date?, to: Date?
        public var level = "", computer = "", mac = "", count = 200
        public init() {}

        func path(_ calendar: Calendar = .current) -> String {
            let first = from.map { calendar.startOfDay(for: $0).ISO8601Format() }
            let end = to.flatMap { calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: $0)) }?.ISO8601Format()
            return "api/client-logs" + Session.query(["from": first, "to": end, "mac": mac.trimmingCharacters(in: .whitespaces),
                                                      "computer": computer.trimmingCharacters(in: .whitespaces), "level": level, "take": String(count)])
        }
    }
    public func clientLogs(_ query: LogQuery = .init()) async throws -> [ClientLogEntry] { try await client.get(query.path()) }
}

/// Any JSON, for objects that are sent back with the fields that this program does not know.
public enum JSONValue: Codable, Hashable, Sendable {
    case null, bool(Bool), int(Int64), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    public init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let v = try? value.decode(Bool.self) { self = .bool(v) }
        else if let v = try? value.decode(Int64.self) { self = .int(v) }
        else if let v = try? value.decode(Double.self) { self = .number(v) }
        else if let v = try? value.decode(String.self) { self = .string(v) }
        else if let v = try? value.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try value.decode([String: JSONValue].self)) }
    }
    public func encode(to encoder: any Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .null: try value.encodeNil()
        case .bool(let v): try value.encode(v)
        case .int(let v): try value.encode(v)
        case .number(let v): try value.encode(v)
        case .string(let v): try value.encode(v)
        case .array(let v): try value.encode(v)
        case .object(let v): try value.encode(v)
        }
    }

    public var text: String {
        switch self {
        case .string(let v): v
        case .int(let v): String(v)
        case .number(let v): String(v)
        default: ""
        }
    }
}

public struct ServerSettings: Equatable, Sendable {
    public var values: [String: JSONValue]
    init(_ values: [String: JSONValue]) { self.values = values }
    public func has(_ name: String) -> Bool { values[name] != nil && values[name] != .null }
    public func text(_ name: String) -> String { values[name]?.text ?? "" }
    public func flag(_ name: String) -> Bool { values[name] == .bool(true) }
}
