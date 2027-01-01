// SPDX-License-Identifier: GPL-3.0-or-later
// What changes the driver packages and driver groups.
import Foundation

/// What the server did with the drivers that it was given.
public struct ImportResult: Decodable, Sendable {
    public struct Skipped: Decodable, Sendable { public var inf: String?, reason: String? }
    public var imported: [DriverPackage]?, duplicates: [DriverPackage]?, skipped: [Skipped]?

    public init(_ jobs: [Job]) {
        let results = jobs.compactMap { $0.result(as: ImportResult.self) }
        imported = results.flatMap { $0.imported ?? [] }
        duplicates = results.flatMap { $0.duplicates ?? [] }
        skipped = results.flatMap { $0.skipped ?? [] }
    }

    public var added: Int { imported?.count ?? 0 }
    public var known: Int { duplicates?.count ?? 0 }
    public var isEmpty: Bool { added + known == 0 }

    /// Everything as lines of text.
    /// - Parameter onlyFileNames: The folders are those of an upload, which mean nothing to the user.
    public func details(onlyFileNames: Bool) -> String {
        var lines: [String] = []
        for (title, packages) in [(tr("DriverAddWizard", "Added.Label"), imported ?? []), (tr("DriverAddWizard", "AlreadyServer.Label"), duplicates ?? [])] where !packages.isEmpty {
            lines.append("\(title) (\(packages.count.formatted())):")
            lines += packages.map { "    \($0.title) (\(Format.list([$0.className ?? "", $0.architecture ?? ""])))" } + [""]
        }
        if let skipped, !skipped.isEmpty {
            lines.append(tr("DriverAddWizard", "Skipped.Label", skipped.count.formatted()))
            lines += skipped.map { file in
                let inf = file.inf ?? ""
                return "    \(onlyFileNames ? String(inf.split(separator: "\\").last ?? "") : inf): \(file.reason ?? "")"
            }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension DriverPackage {
    public var title: String { displayName.flatMap { $0.isEmpty ? nil : $0 } ?? infName ?? "" }
}

extension Session {
    private func package(_ package: DriverPackage) -> String { "api/drivers/" + RestClient.segment(package.id.description) }
    private func group(_ name: String, _ rest: String = "") -> String { "api/driver-groups/" + RestClient.segment(name) + rest }

    // MARK: Packages

    /// With its hardware IDs, which the list does not always have.
    public func details(of package: DriverPackage) async throws -> DriverPackage { try await client.get(self.package(package)) }

    /// Only what changes is sent.
    public func edit(_ package: DriverPackage, name: String? = nil, enabled: Bool? = nil) async throws {
        var body: [String: JSONValue] = [:]
        if let name { body["displayName"] = .string(name) }
        if let enabled { body["enabled"] = .bool(enabled) }
        if !body.isEmpty { try await client.send("PATCH", self.package(package), .json(body)) }
    }
    public func delete(_ package: DriverPackage) async throws { try await client.send("DELETE", self.package(package)) }

    /// - Parameter architectures: Nil for all that the drivers support.
    public func addDrivers(from source: FileSource, architectures: [String]?, groups: [String], isEnabled: Bool) async throws -> Job {
        let body: [String: JSONValue] = ["sourcePath": source.path, "architectures": architectures.map { .array($0.map(JSONValue.string)) } ?? .null,
                                         "driverGroups": .array(groups.map(JSONValue.string)), "enabled": .bool(isEnabled)]
        return try client.decode(await client.send("POST", "api/drivers/import" + source.query, .json(body)))
    }

    // MARK: Groups

    public struct DriverGroupFields: Hashable, Sendable {
        public var name = "", description = "", isEnabled = true, applicability = "Matching", filters: [Filter] = []
        public init() {}
        public init(_ group: DriverGroup) {
            name = group.name
            description = group.description ?? ""
            isEnabled = group.enabled == true
            applicability = group.applicability == "All" ? "All" : "Matching"
            filters = group.filters ?? []
        }
        var body: JSONValue {
            .object(["name": .string(name.trimmingCharacters(in: .whitespaces)), "description": .string(description.trimmingCharacters(in: .whitespaces)),
                     "enabled": .bool(isEnabled), "applicability": .string(applicability),
                     "filters": .array(filters.map { .object(["type": .string($0.type), "policy": .string($0.policy ?? "Include"), "values": .array(($0.values ?? []).map(JSONValue.string))]) })])
        }
    }
    @discardableResult public func createDriverGroup(_ fields: DriverGroupFields) async throws -> DriverGroup {
        try client.decode(await client.send("POST", "api/driver-groups", .json(fields.body)))
    }
    public func save(_ fields: DriverGroupFields, of group: DriverGroup) async throws {
        try await client.send("PUT", self.group(group.name), .json(fields.body))
    }
    public func delete(_ group: DriverGroup) async throws { try await client.send("DELETE", self.group(group.name)) }

    private func ids(_ packages: [DriverPackage]) -> [String: JSONValue] { ["packageIds": .array(packages.map { JSONValue($0.id) })] }
    public func add(_ packages: [DriverPackage], to group: String) async throws {
        try await client.send("POST", self.group(group, "/packages"), .json(ids(packages)))
    }
    public func remove(_ packages: [DriverPackage], from group: String) async throws {
        try await client.send("POST", self.group(group, "/packages/remove"), .json(ids(packages)))
    }
}
